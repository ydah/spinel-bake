# frozen_string_literal: true

# B5: method 1 (Marshal bytes, loaded at startup) against method 2 (a static
# object) on the example table, at several sizes: the build time, the
# binary size, the startup time and the memory right after startup.
#
# Usage: ruby bench/bake/modes.rb SPINEL_CORE
# Env: ROWS (default "1000 100000 1000000"), RUNS (default 11).

require "open3"
require "fileutils"
require "tmpdir"

CORE = File.expand_path(ARGV[0] || abort("usage: modes.rb SPINEL_CORE"))
DIR = __dir__
RUNS = (ENV["RUNS"] || 11).to_i
WORK = Dir.mktmpdir("spinel-bake-modes")

def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def timed(env, *cmd, **opt)
  t = now
  o, e, st = Open3.capture3(env, *cmd, **opt)
  abort "failed: #{cmd.join(' ')}\n#{o}#{e}" unless st.success?
  now - t
end

def startup(bin)
  ts = RUNS.times.map do
    t = now
    system(bin, out: File::NULL) or abort "#{bin} failed"
    (now - t) * 1000
  end
  ts.sort[RUNS / 2]
end

# The peak resident memory of a run, in KiB: /usr/bin/time -l on macOS, -v
# on Linux
def rss(bin)
  mac = RUBY_PLATFORM.include?("darwin")
  _o, e, _st = Open3.capture3("/usr/bin/time", mac ? "-l" : "-v", bin)
  mac ? e[/(\d+)\s+maximum resident set size/, 1].to_i / 1024 : e[/Maximum resident set size \(kbytes\): (\d+)/, 1].to_i
end

puts "| Rows | Mode | Build (s) | Binary (KiB) | Startup (ms) | Peak RSS (KiB) |"
puts "|---|---|---|---|---|---|"
(ENV["ROWS"] || "1000 100000 1000000").split.map(&:to_i).each do |rows|
  system(RbConfig.ruby, File.join(DIR, "gen.rb"), "10", rows.to_s, "1", exception: true)
  src = File.join(DIR, "table")
  env = { "SPINEL_CACHE_DIR" => File.join(WORK, "cache") }
  # a first build runs stage 0, so that the builds below take the value
  # from the cache and their times compare
  timed(env, CORE, File.join(src, "app.rb"), "-o", File.join(WORK, "warm"), "--bake-input=data/*")
  %w[marshal static].each do |mode|
    out = File.join(WORK, "#{rows}-#{mode}")
    b = timed(env, CORE, File.join(src, "app.rb"), "-o", out, "--bake-input=data/*", "--bake-mode=#{mode}")
    printf("| %d | %s | %.1f | %d | %.2f | %d |\n", rows, mode, b, File.size(out) / 1024, startup(out), rss(out))
    $stdout.flush
  end
end
FileUtils.rm_rf(WORK)
