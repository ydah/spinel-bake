# `# spinel: bake`: the specification

This file says what a constant marked `# spinel: bake` means. Two
implementations follow it: spinel-bake (M0, this repository), which writes
a baked copy of the source for an unchanged Spinel, and the core, the
branch `build-time-init` of ydah/spinel, which bakes in the compiler. The
conformance tests (`test/conformance`) check both against it. Where the
two differ today, the last section says so.

The words MUST, MUST NOT and MAY are used as in RFC 2119.

## 1. What a mark means

```ruby
module Kana
  # spinel: bake
  TABLE = read(File.join(__dir__, "../data/kana.tsv")).freeze
end
```

A marked constant is computed once, at build time, by running the files
that define it (stage 0). The program then starts with the value as if
the right side had run, without running it. CRuby reads the mark as a
comment, so the program means the same under CRuby.

A build with marks MUST give a program whose output is the output of the
same program built without the marks, given the same inputs (section 4).
When it cannot, the build MUST stop with an error (section 7).

## 2. Marks

- The mark is the comment `# spinel: bake`, alone on its line. Spaces
  around `spinel:` and at the end of the line do not matter.
- The line right after a mark MUST start a constant assignment
  (`NAME = value` or `Mod::NAME = value`) outside methods, blocks and
  singleton classes. The name MUST be known before the file runs:
  `self::X = v` cannot be marked. (SB0103)
- A mark at the end of a line (`A = 1 # spinel: bake`) is an error.
  (SB0102)
- A comment that starts with `# spinel: bake` and is not the mark, such
  as `# spinel: bake mode=static`, is an error, so that a form of a later
  version is never read as a comment by an older implementation. (SB0106)
- The marks are found in the entry file and in the files that it loads
  with `require_relative` of a string literal, recursively. A build of a
  program that has none stops. (SB0101)
- Each file with a mark MUST be under the root: the nearest directory
  above the entry file that holds `spin.toml`, or else the directory of
  the entry file. (SB0105)

## 3. Files of definitions

Stage 0 loads the file of each marked constant, so that file MUST hold
definitions only. At the top level, and in the bodies of `class` and
`module`, a statement is one of:

- `class`, `module`, `class << self`, `def`, `alias`;
- a constant assignment, marked or not;
- a call without a receiver of `require`, `require_relative`, `attr`,
  `attr_reader`, `attr_writer`, `attr_accessor`, `include`, `extend`,
  `prepend`, `private`, `public`, `protected`, `module_function`,
  `private_constant`, `public_constant`, `alias_method`,
  `define_method`, `private_class_method`, `public_class_method`.

Any other statement is an error with its line. (SB0104) None of these
statements acts outside the file, so running them at build time and again
at startup is the same as running them once.

The files that a marked file loads with `require_relative` are part of
stage 0 too. They need not be files of definitions; they run at build time.

## 4. Stage 0 and the build machine

Stage 0 is the program made of the marked files, run at build time to
compute the values. It runs on the build machine, so it MUST NOT read
anything of that machine that the program would read differently when it
runs, or that the cache does not see. An implementation MUST stop the
build when stage 0 makes one of these reads, with the constant that was
being computed and the code below.

| Read | Code | Allowed by |
|---|---|---|
| A file that is not an input, its attributes (`stat`), the listing of a directory, a path relative to the working directory | SB0201 | `[bake] inputs` |
| Writing a file | SB0201 | - |
| An environment variable | SB0202 | `[bake] allow = ["ENV:NAME"]` |
| The time of day (`Time.now`, `time`, `clock_gettime` of the real-time clock, `gettimeofday`) | SB0203 | `"time"` |
| Random numbers (`rand`, `Random`, `getentropy`, `getrandom`, `arc4random`, `/dev/urandom`) | SB0204 | `"random"` |
| The working or home directory, the user database | SB0205 | - |
| `ARGV`, `$0`, `$PROGRAM_NAME`, `$*` | SB0206 | - |
| The host name (`gethostname`, `uname`) | SB0207 | - |
| A command (`system`, a backquote, `popen`, `spawn`, `fork`, `exec`) | SB0208 | - |
| The network (`socket`, `connect`, `getaddrinfo`) | SB0209 | - |

An input is a file under the root that a pattern of `[bake] inputs`
matches, or that stage 0 loads as Ruby source. Stage 0 MAY read the
attributes of an input and of the directories above it, and list a
directory that an input names (`data/` or `data/*`).

A read through a system call that does not go through the C library is
not seen. Two more checks are there for it:

- On a miss of the cache, stage 0 runs twice. Two different values (the
  Marshal bytes or the `frozen?` flags) stop the build. (SB0210) A
  constant that read an allowed time or random number is left out of the
  comparison; another constant of the same stage 0 is not.
- A value whose bytes hold the path of the root, or of the directory where
  stage 0 ran, stops the build. (SB0211)

An exception or a non-zero exit of stage 0 stops the build. (SB0212)

An implementation SHOULD warn when a file of stage 0 names one of these
reads in its source, and MUST NOT stop for that alone: the read is
stopped only if it runs. (SB0213, a warning)

## 5. Values

### 5.1 What can be baked

A value can be baked when `Marshal.dump` of stage 0 writes it: `nil`,
`true`, `false`, Integer, Float, String, Symbol, Range, Array, Hash, and
objects of the classes of the program made of those. A Proc, an IO, a
singleton object or a Hash with a default proc cannot. (SB0301)

The baked value MUST be equal to the value of stage 0 by `Marshal.dump`,
with the points below.

### 5.2 `frozen?`

Each Array, Hash and String of the value, and the value itself, MUST be
frozen in the program exactly when it was frozen in stage 0. The String
keys of a Hash are frozen, as Ruby makes them. The instance variables of an
object of the program come back as `Marshal.load` makes them: not frozen.

### 5.3 Identity

Two places of the value that hold the same Array, Hash or String in stage
0 (`equal?`) MUST hold the same object in the program. A value that holds
itself (a cycle) MUST hold itself. Two baked constants never share an
object, even when they did in stage 0.

### 5.4 Encodings

A String keeps its bytes and its encoding when the encoding is UTF-8,
US-ASCII or ASCII-8BIT. Spinel has no other encoding.

### 5.5 Integers on 32-bit targets

On wasm32, Integer is 32 bits. A value with an Integer that does not fit
stops the build. (SB0306)

### 5.6 The kind of the constant

Spinel gives each constant a kind (`int_array`, `str_int_hash`, ...). A
baked constant SHOULD have the kind that a literal of the same value
would have, so that the code that reads it does not box the values.
spinel-bake checks the packed form with `spinel --emit-types`: a kind that
differs from the original program's goes back to a literal for a small
value and stops the build for a big one. (SB0305)

## 6. Configuration

`spin.toml` at the root holds the table `[bake]`:

```toml
[bake]
inputs = ["data/*.tsv", "config/"]
allow = ["ENV:LANG", "time"]
mode = "auto"
```

| Key | Type | Default | Meaning |
|---|---|---|---|
| `inputs` | array of strings | `[]` | Globs of the files stage 0 may read, from the root. A directory (ending in `/`, or naming one) stands for all the files under it |
| `allow` | array of strings | `[]` | `ENV:NAME`, `time`, `random`. A name with TOKEN, SECRET, PASSWORD or KEY in it gets a warning (SB0214): its value is baked into the binary |
| `mode` | string | `"auto"` | How M0 writes values: `auto`, `literal`, `packed`, `marshal` (section 8) |

An implementation MUST read `[bake]` strictly. An unknown key, a value of
another type, and TOML that the reader does not take (inline tables,
dotted keys, a table under `[bake]`) stop the build with the line and
the column. (SB0401) Other tables of `spin.toml` are not read.

The command line of the core takes the same settings as
`--bake-input=GLOB` and `--bake-allow=WHAT`.

## 7. Errors

An error names its place and its code, and gives a hint:

```
spinel-bake: lib/conf.rb:7: error[SB0201]: Conf::TABLE: stage 0 read /etc/hostname, which is not an input
  hint: add it to [bake] inputs of spin.toml, or compute it at run time
```

The hundreds name the kind of the error: SB01 marks and definitions, SB02
the reads of stage 0, SB03 values, SB04 the cache, the toolchain and the
configuration, SB05 `--check` and the oracle. `spinel-bake explain CODE`
prints the text of a code. The conformance tests compare the codes and the
places; the words may differ between the implementations.

| Code | Title |
|---|---|
| SB0101 | no constant has the mark |
| SB0102 | the mark is at the end of a line |
| SB0103 | the mark is not right before a constant assignment |
| SB0104 | the file of a baked constant holds a statement that is not a definition |
| SB0105 | the file of a baked constant is outside the root |
| SB0106 | a `# spinel:` comment of an unknown form |
| SB0107 | a syntax error |
| SB0201 | stage 0 read a file that is not an input |
| SB0202 | stage 0 reads the environment |
| SB0203 | stage 0 reads the time |
| SB0204 | stage 0 reads random numbers |
| SB0205 | stage 0 reads the working or home directory |
| SB0206 | stage 0 reads ARGV or $0 |
| SB0207 | stage 0 reads the name of the host |
| SB0208 | stage 0 runs a command |
| SB0209 | stage 0 opens a socket |
| SB0210 | two runs of stage 0 gave two values |
| SB0211 | the value holds a path of the build machine |
| SB0212 | stage 0 raised |
| SB0213 | the static check sees a read of the build machine |
| SB0214 | [bake] allow names a variable that looks like a secret |
| SB0301 | the value has no form to bake |
| SB0302 | the value has a cycle |
| SB0303 | a Hash with a default proc or compare_by_identity |
| SB0304 | the frozen? flags of stage 0 do not match the value |
| SB0305 | the baked constant changed its kind |
| SB0306 | an Integer does not fit 32 bits for wasm32 |
| SB0307 | the value has no literal |
| SB0401 | spin.toml cannot be read |
| SB0402 | spinel failed |
| SB0403 | a program of the toolchain is missing |
| SB0404 | no such entry file |
| SB0405 | spin flags failed |
| SB0406 | the guard did not build |
| SB0501 | --check: two runs give two outputs |
| SB0502 | the oracle: spinel and CRuby give different values |
| SB0503 | the oracle: spinel and CRuby give different frozen? flags |
| SB0504 | stage 0 failed under CRuby |

## 8. How M0 writes a value

The spec does not fix how an implementation puts the value into the
program; the core writes C data. M0 writes Ruby source that an unchanged
Spinel compiles, in one of three forms, chosen for each constant:

| Form | For | At startup |
|---|---|---|
| literal | a small value: fewer than 4096 objects and less than 64 KiB of source | the literal runs. An object held twice is put in a local first |
| packed | a big Array of Integers, Floats or Strings, a big Hash of Strings to Integers or to Strings | the bytes in one String literal are unpacked |
| marshal | a value with a cycle, objects of the program, or a Hash that compares by identity | `Marshal.load` of the bytes, then the `frozen?` flags are put back |

`mode = "auto"` takes the first form of the table that can write the value
and fits it; `literal`, `packed` and `marshal` force one, and a value the
form cannot write stops the build. (SB0302, SB0303, SB0307) The packed and
literal forms keep the kind of the constant; Spinel's `Marshal.load`
answers a general Array or Hash (docs/spinel-workarounds.md, W2).

## 9. The cache

A build MAY reuse the values of an earlier stage 0. It MUST then give the
values that stage 0 would give now: the key of the cache holds, by their
content, everything a value depends on.

- the source of stage 0 and the Ruby files it loads;
- the input files;
- the compiler: its version, its executable, its runtime and headers;
- the flags passed to the compiler;
- `[bake] allow`;
- the guard and the version of the implementation;
- for M0, the CRuby of the oracle.

A change of any of them MUST run stage 0 again. M0 names the parts that
changed since the last bake. Two builds of the same project at the same
time MUST NOT break the cache or the baked tree; the second waits for the
first.

## 10. The two implementations

| Point | Spec | M0 | Core |
|---|---|---|---|
| A mark at the end of a line | error | error | read as a comment (xfail `err_trailing_mark`) |
| Calls allowed in a file of definitions | the list of section 3 | as specified | a shorter list (xfail `defs`) |
| A value that holds a path | error | error | baked (xfail `err_path`) |
| Two runs of stage 0 | on a miss, always | always | always; `--bake-verify` runs past the cache |
| Comparison with CRuby | a feature of the tool, not of the spec | the oracle | none |
| A file that is not an input | error | error | error |
| A read by a relative path | error | error | error |
| The guard of stage 0 | section 4 | `lib/spinel_bake/guard.c` | the same file, `lib/spinel_bake_guard.c` |
| Error codes | section 7 | all | those of stage 0 (SB0105, SB02xx); other stops carry none |
| Objects and shared parts | baked | marshal form | baked |

Each difference is an `# bake-impl-core: xfail` line of a conformance
test; the line goes when the core changes.
