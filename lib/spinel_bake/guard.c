/* The guard of stage 0 (docs/spec.md, "Reads of stage 0").
 *
 * spinel-bake links this file into stage 0 (spinel --link guard.o). It
 * defines the C functions through which a program reads the build
 * machine, so that the calls of the program and of the Spinel runtime
 * come here first. A read that is not allowed writes one line to the
 * standard error and ends stage 0:
 *
 *   spinel-bake-guard: CODE CONST WHAT DETAIL
 *
 * CODE is the code of the error (SB02xx), CONST the number of the constant
 * being computed (-1 for none), WHAT the kind of read and DETAIL its
 * argument. An allowed read of the time or of random numbers writes
 * `spinel-bake-guard: used CONST time|random`, so that the two runs leave
 * that constant out of their comparison.
 *
 * The guard sleeps until stage 0 asks `File.exist?` of the path
 * MAGIC "arm", so the start of the runtime is not checked. MAGIC "const/N"
 * and MAGIC "end" mark the start and the end of the computation of
 * constant N. Its settings come from the environment, read when armed:
 *
 *   SPINEL_BAKE_GUARD_MODE    refuse (stop) or record (write and go on)
 *   SPINEL_BAKE_GUARD_ROOT    the root of the snapshot
 *   SPINEL_BAKE_GUARD_INPUTS  the globs of the inputs, absolute, one a
 *                             line; a directory ends with /
 *   SPINEL_BAKE_GUARD_ALLOW   ENV:NAME, time and random, comma separated
 *   SPINEL_BAKE_GUARD_OUT     the directory stage 0 may write in
 *
 * The real function is found with dlsym(RTLD_NEXT). The same file is
 * meant to be copied into the compiler's implementation unchanged. */

#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>
#include <spawn.h>
#include <pwd.h>
#include <netdb.h>

#ifdef __APPLE__
#define SYM(s) __asm__("_" s)
#else
#define SYM(s) __asm__(s)
#endif

#define MAGIC "/__spinel_bake_guard__/"
#define GUARD_EXIT 86

static int armed, record;
static long cur = -1;
static char root[4096], out[4096], allow[8192], *inputs;
static long last_used_const = -2;
static char last_used_kind;

static void *real(const char *name) {
  void *f = dlsym(RTLD_NEXT, name);
  if (!f) {
    static const char msg[] = "spinel-bake-guard: no real function\n";
    write(2, msg, sizeof msg - 1);
    _exit(GUARD_EXIT);
  }
  return f;
}
#define REAL(type, name) static __typeof__(type) r_; if (!r_) r_ = (__typeof__(type))real(name)

static void put(const char *s) { write(2, s, strlen(s)); }

/* A read that is not allowed: report it, and stop unless recording. */
static int hit(const char *code, const char *what, const char *detail) {
  char buf[64];
  snprintf(buf, sizeof buf, " %ld ", cur);
  put("spinel-bake-guard: ");
  put(code);
  put(buf);
  put(what);
  put(" ");
  put(detail ? detail : "-");
  put("\n");
  if (!record) _exit(GUARD_EXIT);
  return 0;
}

static int allowed(const char *what) {
  size_t n = strlen(what);
  for (const char *p = allow; *p;) {
    const char *e = strchr(p, ',');
    size_t len = e ? (size_t)(e - p) : strlen(p);
    if (len == n && strncmp(p, what, n) == 0) return 1;
    if (!e) break;
    p = e + 1;
  }
  return 0;
}

/* An allowed read of the time or of random numbers, for the two runs. */
static void used(char kind) {
  if (cur == last_used_const && kind == last_used_kind) return;
  last_used_const = cur;
  last_used_kind = kind;
  char buf[96];
  snprintf(buf, sizeof buf, "spinel-bake-guard: used %ld %s\n", cur, kind == 't' ? "time" : "random");
  put(buf);
}

static void arm(void) {
  REAL(char *(*)(const char *), "getenv");
  const char *v;
  record = (v = r_("SPINEL_BAKE_GUARD_MODE")) && strcmp(v, "record") == 0;
  if ((v = r_("SPINEL_BAKE_GUARD_ROOT"))) snprintf(root, sizeof root, "%s", v);
  if ((v = r_("SPINEL_BAKE_GUARD_OUT"))) snprintf(out, sizeof out, "%s", v);
  if ((v = r_("SPINEL_BAKE_GUARD_ALLOW"))) snprintf(allow, sizeof allow, "%s", v);
  inputs = strdup((v = r_("SPINEL_BAKE_GUARD_INPUTS")) ? v : "");
  /* ENV.to_h reads the environment without getenv: the settings go. */
  static const char *names[] = {"SPINEL_BAKE_GUARD_MODE", "SPINEL_BAKE_GUARD_ROOT", "SPINEL_BAKE_GUARD_OUT",
                                "SPINEL_BAKE_GUARD_ALLOW", "SPINEL_BAKE_GUARD_INPUTS"};
  for (size_t i = 0; i < sizeof names / sizeof *names; i++) unsetenv(names[i]);
  armed = 1;
}

/* The magic paths of stage 0. Returns 1 when `path` was one. */
static int magic(const char *path) {
  if (!path || strncmp(path, MAGIC, sizeof MAGIC - 1) != 0) return 0;
  const char *m = path + sizeof MAGIC - 1;
  if (strcmp(m, "arm") == 0) {
    if (!armed) arm();
  } else if (strncmp(m, "const/", 6) == 0) {
    cur = strtol(m + 6, NULL, 10);
  } else if (strcmp(m, "end") == 0) {
    cur = -1;
  }
  errno = ENOENT;
  return 1;
}

/* `path` made absolute and without ., .. and //; 0 for a relative path. */
static int norm(const char *path, char *buf, size_t size) {
  if (!path || path[0] != '/') return 0;
  size_t n = 0;
  buf[0] = 0;
  for (const char *p = path; *p;) {
    while (*p == '/') p++;
    const char *e = strchr(p, '/');
    size_t len = e ? (size_t)(e - p) : strlen(p);
    if (len == 0) break;
    if (len == 1 && p[0] == '.') {
    } else if (len == 2 && p[0] == '.' && p[1] == '.') {
      while (n > 0 && buf[n - 1] != '/') n--;
      if (n > 0) n--;
      buf[n] = 0;
    } else {
      if (n + len + 2 > size) return 0;
      buf[n++] = '/';
      memcpy(buf + n, p, len);
      n += len;
      buf[n] = 0;
    }
    p += len;
  }
  if (n == 0) snprintf(buf, size, "/");
  return 1;
}

static int under(const char *path, const char *dir) {
  size_t n = strlen(dir);
  return n > 0 && strncmp(path, dir, n) == 0 && (path[n] == '/' || path[n] == 0);
}

/* Calls f(glob, len) for each line of the inputs until it returns 1. */
static int each_input(int (*f)(const char *, size_t, const char *), const char *path) {
  for (const char *p = inputs ? inputs : ""; *p;) {
    const char *e = strchr(p, '\n');
    size_t len = e ? (size_t)(e - p) : strlen(p);
    if (len > 0 && f(p, len, path)) return 1;
    if (!e) break;
    p = e + 1;
  }
  return 0;
}

static int input_match(const char *g, size_t len, const char *path) {
  char glob[4096];
  if (len >= sizeof glob) return 0;
  memcpy(glob, g, len);
  glob[len] = 0;
  if (glob[len - 1] == '/') {
    glob[len - 1] = 0;
    return under(path, glob);
  }
  /* Without FNM_PATHNAME a * crosses /, as the files under a directory
   * that a glob names are inputs too. */
  return fnmatch(glob, path, 0) == 0;
}

/* A directory that holds inputs: one the glob names, or one above. */
static int input_dir(const char *g, size_t len, const char *path) {
  size_t lit = strcspn(g, "*?[{");
  if (lit > len) lit = len;
  size_t n = strlen(path);
  if (lit > n && strncmp(g, path, n) == 0 && g[n] == '/') return 1;
  if (g[len - 1] == '/' && n + 1 >= len && strncmp(g, path, len - 1) == 0 &&
      (path[len - 1] == '/' || path[len - 1] == 0))
    return 1;
  return 0;
}

/* A directory whose listing is the inputs: under a directory input, or D
 * of a glob D/ * or D/ ** . */
static int input_listing(const char *g, size_t len, const char *path) {
  size_t n = strlen(path);
  if (g[len - 1] == '/') return n + 1 >= len && strncmp(g, path, len - 1) == 0 && (path[len - 1] == '/' || path[len - 1] == 0);
  if (len == n + 2 && strncmp(g, path, n) == 0 && g[n] == '/' && g[n + 1] == '*') return 1;
  const char *ss = strstr(g, "/**");
  if (ss && (size_t)(ss - g) < len) {
    size_t p = (size_t)(ss - g);
    return n >= p && strncmp(g, path, p) == 0 && (path[p] == '/' || path[p] == 0);
  }
  return 0;
}

static int random_dev(const char *p) {
  return strcmp(p, "/dev/urandom") == 0 || strcmp(p, "/dev/random") == 0;
}

/* Checks a read of the file `path`. Returns 1 to go on. */
static int check_read(const char *path, const char *what) {
  if (!armed) return 1;
  char p[4096];
  if (!norm(path, p, sizeof p)) return hit("SB0201", what, path);
  if (strcmp(p, "/dev/null") == 0) return 1;
  if (random_dev(p)) {
    if (allowed("random")) return used('r'), 1;
    return hit("SB0204", what, p);
  }
  if (out[0] && under(p, out)) return 1;
  if (under(p, root) && each_input(input_match, p)) return 1;
  return hit("SB0201", what, p);
}

/* The attributes of `path`: of an input, or of a directory above one. */
static int check_stat(const char *path, const char *what) {
  if (!armed) return 1;
  char p[4096];
  if (!norm(path, p, sizeof p)) return hit("SB0201", what, path);
  if (out[0] && under(p, out)) return 1;
  if (strcmp(p, "/dev/null") == 0) return 1;
  /* The directories above the snapshot, which a glob walks down. */
  if (root[0] && under(root, p)) return 1;
  if (under(p, root) && (each_input(input_match, p) || each_input(input_dir, p))) return 1;
  return hit("SB0201", what, p);
}

static int check_listing(const char *path) {
  if (!armed) return 1;
  char p[4096];
  if (!norm(path, p, sizeof p)) return hit("SB0201", "opendir", path);
  if (under(p, root) && each_input(input_listing, p)) return 1;
  return hit("SB0201", "opendir", p);
}

static int check_write(const char *path) {
  if (!armed) return 1;
  char p[4096];
  if (norm(path, p, sizeof p) && (strcmp(p, "/dev/null") == 0 || (out[0] && under(p, out)))) return 1;
  return hit("SB0201", "write", path);
}

/* ---- the environment ---- */

char *g_getenv(const char *name) SYM("getenv");
char *g_getenv(const char *name) {
  REAL(char *(*)(const char *), "getenv");
  if (armed && name && strncmp(name, "SPINEL_", 7) != 0) {
    char key[512];
    snprintf(key, sizeof key, "ENV:%s", name);
    if (!allowed(key)) hit("SB0202", "getenv", name);
  }
  return r_(name);
}

#ifdef __linux__
char *g_secure_getenv(const char *name) SYM("secure_getenv");
char *g_secure_getenv(const char *name) {
  REAL(char *(*)(const char *), "secure_getenv");
  if (armed && name && strncmp(name, "SPINEL_", 7) != 0) {
    char key[512];
    snprintf(key, sizeof key, "ENV:%s", name);
    if (!allowed(key)) hit("SB0202", "getenv", name);
  }
  return r_(name);
}
#endif

/* ---- the time ---- */

static void check_time(const char *what) {
  if (!armed) return;
  if (allowed("time")) used('t');
  else hit("SB0203", what, NULL);
}

time_t g_time(time_t *t) SYM("time");
time_t g_time(time_t *t) {
  REAL(time_t (*)(time_t *), "time");
  check_time("time");
  return r_(t);
}

int g_clock_gettime(clockid_t c, struct timespec *ts) SYM("clock_gettime");
int g_clock_gettime(clockid_t c, struct timespec *ts) {
  REAL(int (*)(clockid_t, struct timespec *), "clock_gettime");
  int wall = c == CLOCK_REALTIME;
#ifdef CLOCK_REALTIME_COARSE
  wall = wall || c == CLOCK_REALTIME_COARSE;
#endif
  if (wall) check_time("clock_gettime");
  return r_(c, ts);
}

int g_gettimeofday(struct timeval *tv, void *tz) SYM("gettimeofday");
int g_gettimeofday(struct timeval *tv, void *tz) {
  REAL(int (*)(struct timeval *, void *), "gettimeofday");
  check_time("gettimeofday");
  return r_(tv, tz);
}

/* ---- random numbers ---- */

static void check_random(const char *what) {
  if (!armed) return;
  if (allowed("random")) used('r');
  else hit("SB0204", what, NULL);
}

int g_getentropy(void *buf, size_t n) SYM("getentropy");
int g_getentropy(void *buf, size_t n) {
  REAL(int (*)(void *, size_t), "getentropy");
  check_random("getentropy");
  return r_(buf, n);
}

#ifdef __linux__
ssize_t g_getrandom(void *buf, size_t n, unsigned flags) SYM("getrandom");
ssize_t g_getrandom(void *buf, size_t n, unsigned flags) {
  REAL(ssize_t (*)(void *, size_t, unsigned), "getrandom");
  check_random("getrandom");
  return r_(buf, n, flags);
}
#endif

#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || \
    (defined(__GLIBC__) && (__GLIBC__ > 2 || __GLIBC_MINOR__ >= 36))
void g_arc4random_buf(void *buf, size_t n) SYM("arc4random_buf");
void g_arc4random_buf(void *buf, size_t n) {
  REAL(void (*)(void *, size_t), "arc4random_buf");
  check_random("arc4random_buf");
  r_(buf, n);
}

uint32_t g_arc4random(void) SYM("arc4random");
uint32_t g_arc4random(void) {
  REAL(uint32_t (*)(void), "arc4random");
  check_random("arc4random");
  return r_();
}

uint32_t g_arc4random_uniform(uint32_t n) SYM("arc4random_uniform");
uint32_t g_arc4random_uniform(uint32_t n) {
  REAL(uint32_t (*)(uint32_t), "arc4random_uniform");
  check_random("arc4random_uniform");
  return r_(n);
}
#endif

/* ---- the working and the home directory ---- */

char *g_getcwd(char *buf, size_t n) SYM("getcwd");
char *g_getcwd(char *buf, size_t n) {
  REAL(char *(*)(char *, size_t), "getcwd");
  if (armed) hit("SB0205", "getcwd", NULL);
  return r_(buf, n);
}

struct passwd *g_getpwnam(const char *name) SYM("getpwnam");
struct passwd *g_getpwnam(const char *name) {
  REAL(struct passwd *(*)(const char *), "getpwnam");
  if (armed) hit("SB0205", "getpwnam", name);
  return r_(name);
}

struct passwd *g_getpwuid(uid_t uid) SYM("getpwuid");
struct passwd *g_getpwuid(uid_t uid) {
  REAL(struct passwd *(*)(uid_t), "getpwuid");
  if (armed) hit("SB0205", "getpwuid", NULL);
  return r_(uid);
}

/* ---- files ---- */

static int writes(int flags) { return (flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC | O_APPEND)) != 0; }

static int check_open(const char *path, int flags) {
  if (magic(path)) return 0;
  if (writes(flags)) return check_write(path);
#ifdef O_DIRECTORY
  if (flags & O_DIRECTORY) return check_listing(path);
#endif
  return check_read(path, "open");
}

int g_open(const char *path, int flags, ...) SYM("open");
int g_open(const char *path, int flags, ...) {
  REAL(int (*)(const char *, int, ...), "open");
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  if (!check_open(path, flags)) return -1;
  return r_(path, flags, mode);
}

int g_openat(int fd, const char *path, int flags, ...) SYM("openat");
int g_openat(int fd, const char *path, int flags, ...) {
  REAL(int (*)(int, const char *, int, ...), "openat");
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  /* ponytail: a path relative to a directory other than the working one
   * is let through; the directory itself was opened through a check. */
  if ((path && path[0] == '/') || fd == AT_FDCWD) {
    if (!check_open(path, flags)) return -1;
  }
  return r_(fd, path, flags, mode);
}

static int fopen_writes(const char *mode) { return mode && strpbrk(mode, "wa+") != NULL; }

static FILE *fopen_with(const char *name, const char *path, const char *mode) {
  if (magic(path)) return NULL;
  if (!(fopen_writes(mode) ? check_write(path) : check_read(path, "fopen"))) return NULL;
  FILE *(*f)(const char *, const char *) = (FILE * (*)(const char *, const char *)) real(name);
  return f(path, mode);
}

FILE *g_fopen(const char *path, const char *mode) SYM("fopen");
FILE *g_fopen(const char *path, const char *mode) { return fopen_with("fopen", path, mode); }

#ifdef __APPLE__
FILE *g_fopen_ext(const char *path, const char *mode) SYM("fopen$DARWIN_EXTSN");
FILE *g_fopen_ext(const char *path, const char *mode) { return fopen_with("fopen$DARWIN_EXTSN", path, mode); }
#endif

#ifdef __linux__
int g_open64(const char *path, int flags, ...) SYM("open64");
int g_open64(const char *path, int flags, ...) {
  REAL(int (*)(const char *, int, ...), "open64");
  va_list ap;
  va_start(ap, flags);
  int mode = (flags & O_CREAT) ? va_arg(ap, int) : 0;
  va_end(ap);
  if (!check_open(path, flags)) return -1;
  return r_(path, flags, mode);
}

FILE *g_fopen64(const char *path, const char *mode) SYM("fopen64");
FILE *g_fopen64(const char *path, const char *mode) { return fopen_with("fopen64", path, mode); }
#endif

FILE *g_freopen(const char *path, const char *mode, FILE *f) SYM("freopen");
FILE *g_freopen(const char *path, const char *mode, FILE *f) {
  REAL(FILE *(*)(const char *, const char *, FILE *), "freopen");
  if (path && !(fopen_writes(mode) ? check_write(path) : check_read(path, "freopen"))) return NULL;
  return r_(path, mode, f);
}

/* ---- the attributes of files and the listing of directories ---- */

#define STAT_LIKE(gname, sym, type)                                \
  int gname(const char *path, type *st) SYM(sym);                  \
  int gname(const char *path, type *st) {                          \
    REAL(int (*)(const char *, type *), sym);                      \
    if (magic(path)) return -1;                                    \
    if (!check_stat(path, sym)) return (errno = ENOENT), -1;       \
    return r_(path, st);                                           \
  }

STAT_LIKE(g_stat, "stat", struct stat)
STAT_LIKE(g_lstat, "lstat", struct stat)
#if defined(__APPLE__) && defined(__x86_64__)
STAT_LIKE(g_stat64i, "stat$INODE64", struct stat)
STAT_LIKE(g_lstat64i, "lstat$INODE64", struct stat)
#endif
#ifdef __linux__
STAT_LIKE(g_stat64, "stat64", struct stat64)
STAT_LIKE(g_lstat64, "lstat64", struct stat64)
#endif

int g_fstatat(int fd, const char *path, struct stat *st, int flags) SYM("fstatat");
int g_fstatat(int fd, const char *path, struct stat *st, int flags) {
  REAL(int (*)(int, const char *, struct stat *, int), "fstatat");
  if (magic(path)) return -1;
  if (((path && path[0] == '/') || fd == AT_FDCWD) && !check_stat(path, "fstatat")) return (errno = ENOENT), -1;
  return r_(fd, path, st, flags);
}

int g_access(const char *path, int mode) SYM("access");
int g_access(const char *path, int mode) {
  REAL(int (*)(const char *, int), "access");
  if (magic(path)) return -1;
  if (!check_stat(path, "access")) return (errno = ENOENT), -1;
  return r_(path, mode);
}

int g_faccessat(int fd, const char *path, int mode, int flags) SYM("faccessat");
int g_faccessat(int fd, const char *path, int mode, int flags) {
  REAL(int (*)(int, const char *, int, int), "faccessat");
  if (magic(path)) return -1;
  if (((path && path[0] == '/') || fd == AT_FDCWD) && !check_stat(path, "faccessat")) return (errno = ENOENT), -1;
  return r_(fd, path, mode, flags);
}

ssize_t g_readlink(const char *path, char *buf, size_t n) SYM("readlink");
ssize_t g_readlink(const char *path, char *buf, size_t n) {
  REAL(ssize_t (*)(const char *, char *, size_t), "readlink");
  if (!check_stat(path, "readlink")) return (errno = ENOENT), -1;
  return r_(path, buf, n);
}

DIR *g_opendir(const char *path) SYM("opendir");
DIR *g_opendir(const char *path) {
  REAL(DIR *(*)(const char *), "opendir");
  if (!check_listing(path)) return (errno = ENOENT), NULL;
  return r_(path);
}

#if defined(__APPLE__) && defined(__x86_64__)
DIR *g_opendir64i(const char *path) SYM("opendir$INODE64");
DIR *g_opendir64i(const char *path) {
  REAL(DIR *(*)(const char *), "opendir$INODE64");
  if (!check_listing(path)) return (errno = ENOENT), NULL;
  return r_(path);
}
#endif

/* ---- the host ---- */

int g_gethostname(char *name, size_t n) SYM("gethostname");
int g_gethostname(char *name, size_t n) {
  REAL(int (*)(char *, size_t), "gethostname");
  if (armed) hit("SB0207", "gethostname", NULL);
  return r_(name, n);
}

int g_uname(struct utsname *u) SYM("uname");
int g_uname(struct utsname *u) {
  REAL(int (*)(struct utsname *), "uname");
  if (armed) hit("SB0207", "uname", NULL);
  return r_(u);
}

/* ---- commands ---- */

static void check_command(const char *what, const char *cmd) {
  if (armed) hit("SB0208", what, cmd);
}

static FILE *popen_with(const char *name, const char *cmd, const char *mode) {
  check_command("popen", cmd);
  FILE *(*f)(const char *, const char *) = (FILE * (*)(const char *, const char *)) real(name);
  return f(cmd, mode);
}

FILE *g_popen(const char *cmd, const char *mode) SYM("popen");
FILE *g_popen(const char *cmd, const char *mode) { return popen_with("popen", cmd, mode); }

#ifdef __APPLE__
FILE *g_popen_ext(const char *cmd, const char *mode) SYM("popen$DARWIN_EXTSN");
FILE *g_popen_ext(const char *cmd, const char *mode) { return popen_with("popen$DARWIN_EXTSN", cmd, mode); }
#endif

int g_system(const char *cmd) SYM("system");
int g_system(const char *cmd) {
  REAL(int (*)(const char *), "system");
  check_command("system", cmd);
  return r_(cmd);
}

pid_t g_fork(void) SYM("fork");
pid_t g_fork(void) {
  REAL(pid_t (*)(void), "fork");
  check_command("fork", NULL);
  return r_();
}

int g_execve(const char *path, char *const argv[], char *const envp[]) SYM("execve");
int g_execve(const char *path, char *const argv[], char *const envp[]) {
  REAL(int (*)(const char *, char *const[], char *const[]), "execve");
  check_command("execve", path);
  return r_(path, argv, envp);
}

int g_execvp(const char *file, char *const argv[]) SYM("execvp");
int g_execvp(const char *file, char *const argv[]) {
  REAL(int (*)(const char *, char *const[]), "execvp");
  check_command("execvp", file);
  return r_(file, argv);
}

int g_execl(const char *path, const char *arg, ...) SYM("execl");
int g_execl(const char *path, const char *arg, ...) {
  check_command("execl", path);
  char *argv[64];
  int n = 0;
  va_list ap;
  va_start(ap, arg);
  for (const char *a = arg; a && n < 63; a = va_arg(ap, const char *)) argv[n++] = (char *)a;
  va_end(ap);
  argv[n] = NULL;
  REAL(int (*)(const char *, char *const[]), "execv");
  return r_(path, argv);
}

int g_posix_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *fa,
                         const posix_spawnattr_t *at, char *const argv[], char *const envp[]) SYM("posix_spawn");
int g_posix_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *fa,
                         const posix_spawnattr_t *at, char *const argv[], char *const envp[]) {
  REAL(int (*)(pid_t *, const char *, const posix_spawn_file_actions_t *, const posix_spawnattr_t *,
               char *const[], char *const[]),
       "posix_spawn");
  check_command("posix_spawn", path);
  return r_(pid, path, fa, at, argv, envp);
}

int g_posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa,
                          const posix_spawnattr_t *at, char *const argv[], char *const envp[]) SYM("posix_spawnp");
int g_posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa,
                          const posix_spawnattr_t *at, char *const argv[], char *const envp[]) {
  REAL(int (*)(pid_t *, const char *, const posix_spawn_file_actions_t *, const posix_spawnattr_t *,
               char *const[], char *const[]),
       "posix_spawnp");
  check_command("posix_spawnp", file);
  return r_(pid, file, fa, at, argv, envp);
}

/* ---- the network ---- */

int g_socket(int d, int t, int p) SYM("socket");
int g_socket(int d, int t, int p) {
  REAL(int (*)(int, int, int), "socket");
  if (armed) hit("SB0209", "socket", NULL);
  return r_(d, t, p);
}

int g_connect(int fd, const struct sockaddr *a, socklen_t n) SYM("connect");
int g_connect(int fd, const struct sockaddr *a, socklen_t n) {
  REAL(int (*)(int, const struct sockaddr *, socklen_t), "connect");
  if (armed) hit("SB0209", "connect", NULL);
  return r_(fd, a, n);
}

int g_getaddrinfo(const char *host, const char *serv, const struct addrinfo *h, struct addrinfo **res)
    SYM("getaddrinfo");
int g_getaddrinfo(const char *host, const char *serv, const struct addrinfo *h, struct addrinfo **res) {
  REAL(int (*)(const char *, const char *, const struct addrinfo *, struct addrinfo **), "getaddrinfo");
  if (armed) hit("SB0209", "getaddrinfo", host);
  return r_(host, serv, h, res);
}
