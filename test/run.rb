# frozen_string_literal: true

# Runs the tests of spinel-bake. Usage: ruby test/run.rb [SPINEL]
#
# - The conformance tests (test/conformance/run.rb) with spinel-bake.
# - A directory in inputs stays out of the baked tree.
# - The cache (T8): a second bake of the same inputs does not run stage 0,
#   and a change of an input runs it again.
# - test/suggest/app.rb: the list of --suggest (T9), with no times, and
#   suggest --apply.
# - A project of spin: the flags of spin flags, spin.lock in the key.
# - The commands explain, cache and doctor, and --format=json.
# - The errors of the command line.

require "open3"
require "fileutils"
require "tmpdir"
require "json"
require_relative "conformance/run"

ROOT = File.expand_path("..", __dir__)
TOOL = File.join(ROOT, "bin/spinel-bake")
SPINEL = File.expand_path(ARGV[0] || ENV["SPINEL"] || "spinel")
WORK = Dir.mktmpdir("spinel-bake-test")
$fail = 0
$pass = 0

def bake(*args)
  o, e, st = Open3.capture3(RbConfig.ruby, TOOL, "--spinel", SPINEL, *args)
  [o, e, st.success?]
end

def check(name, got, want)
  if got == want
    $pass += 1
    puts "ok   #{name}"
  else
    $fail += 1
    puts "FAIL #{name}\n--- want\n#{want}--- got\n#{got}"
  end
end

# Copies a directory of the tests into `dir`, without the build/ that a
# bake by hand may have left there.
def copy(from, dir)
  FileUtils.cp_r(File.join(ROOT, from, "."), dir)
  FileUtils.rm_rf(File.join(dir, "build"))
end

$fail += Conformance.main(:m0, SPINEL)

bake("-o", File.join(WORK, "lines"), File.join(ROOT, "test/conformance/dir/lines.rb"))
check("inputs: a directory stays out of the baked tree",
      Dir.exist?(File.join(WORK, "lines/baked/data")).to_s + "\n", "false\n")

# T8: the cache.
Dir.mktmpdir do |dir|
  copy("test/conformance/bake", dir)
  work = File.join(dir, "build/bake")
  runs = 3.times.map do |i|
    File.write(File.join(dir, "data/kana.tsv"), "ta\tタ\n", mode: "a") if i == 2
    bake("-o", work, File.join(dir, "kana.rb"))[1].include?("stage 0: cached")
  end
  check("cache: miss, hit, miss after an input change", runs.inspect + "\n", "[false, true, false]\n")

  # Another spinel: a wrapper of the same spinel, changed by a comment.
  wrap = File.join(dir, "spinel-wrap")
  runs = 3.times.map do |i|
    File.write(wrap, "#!/bin/sh\n# #{i / 2}\nexec #{SPINEL} \"$@\"\n")
    File.chmod(0o755, wrap)
    o, e, = Open3.capture3(RbConfig.ruby, TOOL, "--spinel", wrap, "-o", work, File.join(dir, "kana.rb"))
    (o + e).include?("stage 0: cached")
  end
  check("cache: miss, hit, miss after a change of spinel", runs.inspect + "\n", "[false, true, false]\n")
end

# Two bakes of one project at once: both succeed, and stage 0 runs once.
Dir.mktmpdir do |dir|
  copy("test/conformance/bake", dir)
  res = 2.times.map { Thread.new { bake("-o", File.join(dir, "build/bake"), "--check", File.join(dir, "kana.rb")) } }.map(&:value)
  ran = res.count { |_, e, _| !e.include?("stage 0: cached") }
  check("two bakes at once", [res.map { |_, _, ok| ok }, ran].inspect + "\n", "[[true, true], 1]\n")
end

# T9: --suggest.
o, e, = bake("-o", File.join(WORK, "suggest"), "--suggest", File.join(ROOT, "test/suggest/app.rb"))
got = (o + e).gsub(/^ +(?:[\d.]+ ms|-) +/, "  ")
check("suggest", got, File.read(File.join(ROOT, "test/suggest/app.expected")))

# suggest --apply marks the candidate, bakes and checks. Names::ALL reads
# an input at run time, which the baked tree leaves out: without it.
Dir.mktmpdir do |dir|
  copy("test/suggest", dir)
  app = File.join(dir, "app.rb")
  File.write(app, File.read(app).gsub(/^.*[Nn]ames.*\n/, ""))
  _, e, ok = bake("suggest", "--apply", app)
  marked = File.read(File.join(dir, "lib/words.rb"))[/# spinel: bake\n.*/]
  check("suggest --apply", [ok, marked, e.lines.last].inspect + "\n",
        [true, "# spinel: bake\n  INDEX = build(LIMIT)", "spinel-bake: marked Words::INDEX\n"].inspect + "\n")
  # The fixture as it is: the check fails, and the marks are taken back.
  copy("test/suggest", dir)
  _, e, ok = bake("suggest", "--apply", app)
  check("suggest --apply takes the marks back",
        [ok, File.read(File.join(dir, "lib/words.rb")).include?("bake"), e.include?("taken back")].inspect + "\n",
        "[false, false, true]\n")
end

# A project of spin: spin flags gives the flags, and spin.lock is in the key.
spin = File.join(File.dirname(File.realpath(SPINEL)), "spin")
if File.executable?(spin)
  Dir.mktmpdir do |dir|
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "spin.toml"), "[package]\nname = \"app\"\nversion = \"0.1.0\"\n")
    File.write(File.join(dir, "lib/a.rb"), "module A\n  # spinel: bake\n  X = (1..10).sum\nend\n")
    File.write(File.join(dir, "app.rb"), "require_relative \"lib/a\"\np A::X\n")
    lines = 3.times.map do |i|
      File.write(File.join(dir, "spin.lock"), "# #{i / 2}\n")
      bake("check", File.join(dir, "app.rb"))[1].lines.first.sub(/\(\h{12}\)/, "(KEY)")
    end
    check("spin: flags, and spin.lock in the key", lines.join,
          "spinel-bake: stage 0: not cached (no earlier bake)\nspinel-bake: stage 0: cached (KEY)\n" \
          "spinel-bake: stage 0: not cached (changed: toolchain spin lock)\n")
  end
else
  puts "skip spin: no #{spin}"
end

# explain, cache, doctor and --format=json.
o, = bake("explain", "SB0201")
check("explain", o.lines.first, "SB0201: stage 0 read a file that is not an input\n")
Dir.mktmpdir do |dir|
  copy("test/conformance/bake", dir)
  kana = File.join(dir, "kana.rb")
  got = [bake("cache", "explain", kana)[0]]
  bake(kana)
  got << bake("cache", "explain", kana)[0].sub(/\(\h{12}\)/, "(KEY)")
  File.write(File.join(dir, "data/kana.tsv"), "ta\tタ\n", mode: "a")
  got << bake("cache", "explain", kana)[0]
  got << "#{bake('cache', 'status', kana)[0].lines.size}\n"
  check("cache explain and status", got.join,
        "stage 0: not cached (no earlier bake)\nstage 0: cached (KEY)\n" \
        "stage 0: not cached (changed: inputs data/kana.tsv)\n1\n")
  _, e, = bake("--format=json", File.join(dir, "err_env.rb"))
  last = JSON.parse(e.lines.last)
  check("--format=json", [last["code"], last["file"], last["line"]].inspect + "\n", "[\"SB0202\", \"lib/err_env.rb\", 3]\n")
end
o, _, ok = bake("doctor")
check("doctor", [ok, o.lines.grep(/^FAIL/)].inspect + "\n", "[true, []]\n")

# The errors of the command line, with no backtrace.
_, e, = bake("--bogus", File.join(ROOT, "test/conformance/bake/kana.rb"))
check("an unknown option", e, "spinel-bake: invalid option: --bogus\n")
_, e, = Open3.capture3(RbConfig.ruby, TOOL, "--spinel", "/nonexistent/spinel",
                       "-o", File.join(WORK, "nospinel"), File.join(ROOT, "test/conformance/bake/kana.rb"))
check("no spinel", e.lines.first, "spinel-bake: error[SB0403]: no such program: /nonexistent/spinel\n")

FileUtils.rm_rf(WORK)
puts "#{$pass} passed, #{$fail} failed"
exit($fail.zero?)
