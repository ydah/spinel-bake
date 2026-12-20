# frozen_string_literal: true

# Measures the examples: the build time, the binary size and the startup
# time of the original source, the baked tree of spinel-bake (M0: Ruby
# literals, and --mode=auto, which packs a big value), and, with SPINEL_CORE, the build of the core (`# spinel: bake`
# in the compiler, branch build-time-init of the fork, --bake-mode=auto).
#
# Usage: ruby bench/bake/measure.rb SPINEL [SPINEL_CORE]
# Env: WORDS (default "10000 100000 1000000"), LITERAL_MAX (default 10000:
# the M0 literal of a bigger dictionary takes too long to compile), RUNS.

require "open3"
require "fileutils"
require "tmpdir"

SPINEL = File.expand_path(ARGV[0] || abort("usage: measure.rb SPINEL [SPINEL_CORE]"))
CORE = ARGV[1] && File.expand_path(ARGV[1])
DIR = __dir__
TOOL = File.expand_path("../../bin/spinel-bake", DIR)
RUNS = (ENV["RUNS"] || 11).to_i
LITERAL_MAX = (ENV["LITERAL_MAX"] || 10_000).to_i
WORK = Dir.mktmpdir("spinel-bake-bench")

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def timed(*cmd, **opt)
  t = now
  o, e, st = Open3.capture3(*cmd, **opt)
  abort "failed: #{cmd.join(' ')}\n#{o}#{e}" unless st.success?
  now - t
end

# The median wall time of RUNS runs, in ms
def startup(bin, dir)
  ts = RUNS.times.map do
    t = now
    _o, _e, st = Open3.capture3(bin, chdir: dir)
    abort "#{bin} failed" unless st.success?
    (now - t) * 1000
  end
  ts.sort[RUNS / 2]
end

def row(name, way, build, bin, dir)
  format("| %s | %s | %.1f | %d | %.2f |", name, way, build, File.size(bin) / 1024, startup(bin, dir))
end

rows = []
cases = (ENV["WORDS"] || "10000 100000 1000000").split.map { |w| ["dict", w.to_i] } +
        [["table", 10_000], ["config", 10_000]]
cases.each do |ex, words|
  system(RbConfig.ruby, File.join(DIR, "gen.rb"), words.to_s, "10000", "1000", exception: true)
  src = File.join(DIR, ex)
  name = ex == "dict" ? "dict (#{words} words)" : ex == "table" ? "table (10000 rows)" : "config (1000 sections)"
  out = File.join(WORK, "#{ex}-#{words}")
  FileUtils.mkdir_p(out)
  b = timed(SPINEL, File.join(src, "app.rb"), "-o", "#{out}/orig")
  rows << row(name, "original", b, "#{out}/orig", src)
  if ex != "dict" || words <= LITERAL_MAX
    t0 = timed(RbConfig.ruby, TOOL, "--spinel", SPINEL, "--mode", "literal", "-o", "#{out}/m0",
               File.join(src, "app.rb"))
    b = timed(SPINEL, "#{out}/m0/baked/app.rb", "-o", "#{out}/lit")
    rows << row(name, "M0 literal", t0 + b, "#{out}/lit", "#{out}/m0/baked")
  end
  t0 = timed(RbConfig.ruby, TOOL, "--spinel", SPINEL, "-o", "#{out}/auto", File.join(src, "app.rb"))
  b = timed(SPINEL, "#{out}/auto/baked/app.rb", "-o", "#{out}/packed")
  rows << row(name, "M0 auto", t0 + b, "#{out}/packed", "#{out}/auto/baked")
  next unless CORE
  env = { "SPINEL_CACHE_DIR" => File.join(WORK, "cache") }
  b = timed(env, CORE, File.join(src, "app.rb"), "-o", "#{out}/m1", "--bake-input=data/*")
  rows << row(name, "core", b, "#{out}/m1", "/")
  b = timed(env, CORE, File.join(src, "app.rb"), "-o", "#{out}/m1", "--bake-input=data/*")
  rows << row(name, "core, cached", b, "#{out}/m1", "/")
end
FileUtils.rm_rf(WORK)
puts "| Example | Build | Build time (s) | Binary (KiB) | Startup, median of #{RUNS} (ms) |"
puts "|---|---|---|---|---|"
puts rows
