# frozen_string_literal: true

# Runs the tests of spinel-bake. Usage: ruby test/run.rb [SPINEL]
#
# - The conformance tests (test/conformance/run.rb) with spinel-bake.
# - A directory in inputs stays out of the baked tree.
# - The cache (T8): a second bake of the same inputs does not run stage 0,
#   and a change of an input runs it again.
# - test/suggest/app.rb: the list of --suggest (T9), with no times.
# - The errors of the command line.

require "open3"
require "fileutils"
require "tmpdir"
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

$fail += Conformance.main(:m0, SPINEL)

bake("-o", File.join(WORK, "lines"), File.join(ROOT, "test/conformance/dir/lines.rb"))
check("inputs: a directory stays out of the baked tree",
      Dir.exist?(File.join(WORK, "lines/baked/data")).to_s + "\n", "false\n")

# T8: the cache.
Dir.mktmpdir do |dir|
  FileUtils.cp_r(File.join(ROOT, "test/conformance/bake/."), dir)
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
  FileUtils.cp_r(File.join(ROOT, "test/conformance/bake/."), dir)
  res = 2.times.map { Thread.new { bake("-o", File.join(dir, "build/bake"), "--check", File.join(dir, "kana.rb")) } }.map(&:value)
  ran = res.count { |_, e, _| !e.include?("stage 0: cached") }
  check("two bakes at once", [res.map { |_, _, ok| ok }, ran].inspect + "\n", "[[true, true], 1]\n")
end

# T9: --suggest.
o, e, = bake("-o", File.join(WORK, "suggest"), "--suggest", File.join(ROOT, "test/suggest/app.rb"))
got = (o + e).gsub(/^ +(?:[\d.]+ ms|-) +/, "  ")
check("suggest", got, File.read(File.join(ROOT, "test/suggest/app.expected")))

# The errors of the command line, with no backtrace.
_, e, = bake("--bogus", File.join(ROOT, "test/conformance/bake/kana.rb"))
check("an unknown option", e, "spinel-bake: invalid option: --bogus\n")
_, e, = Open3.capture3(RbConfig.ruby, TOOL, "--spinel", "/nonexistent/spinel",
                       "-o", File.join(WORK, "nospinel"), File.join(ROOT, "test/conformance/bake/kana.rb"))
check("no spinel", e.lines.first, "spinel-bake: error[SB0403]: no such program: /nonexistent/spinel\n")

FileUtils.rm_rf(WORK)
puts "#{$pass} passed, #{$fail} failed"
exit($fail.zero?)
