# frozen_string_literal: true

# The conformance tests of `# spinel: bake` (docs/spec.md), shared by the
# two implementations. Usage:
#
#   ruby test/conformance/run.rb --impl=m0 --spinel=SPINEL [CASE.rb ...]
#   ruby test/conformance/run.rb --impl=core --spinel=SPINEL_OF_THE_BRANCH
#
# A case is NAME.rb with NAME.rb.expected beside it, under a directory
# with spin.toml (the root of the case) that may hold lib/ and data/. The
# expected file is the output of the program, or, for a case that must
# stop, `FILE:LINE: error[CODE]`: the place and the code of the error
# (FILE:LINE may be left out; `error[SB0204|SB0210]` takes either code).
# NAME.rb.m0.expected or NAME.rb.core.expected
# take the place of it for one implementation. Comments at the top:
#
#   # bake-baked: A::B C      the constants that must be baked
#   # bake-flags: --bake-x    more flags of the core
#   # bake-env: NAME=VALUE    the environment of the build
#   # bake-impl-core: xfail REASON   the implementation is known to differ
#   # bake-impl-m0: skip REASON      the case does not apply to it
#
# An xfail that passes fails, so that its line goes. A stop of the core
# with no code (`spinel: FILE:LINE: error[CODE]: ...`) passes a case that
# must stop.
#
# With --impl=core and SPINEL_CORE_SRC (the checkout of the branch), the
# guard of the core, lib/spinel_bake_guard.c there, must be the same file
# as lib/spinel_bake/guard.c here.

require "open3"
require "fileutils"
require "tmpdir"
require "rbconfig"
require_relative "../../lib/spinel_bake/diagnostic"
require_relative "../../lib/spinel_bake/config"

module Conformance
  DIR = __dir__
  TOOL = File.expand_path("../../bin/spinel-bake", __dir__)
  ERROR = /\A(?:(\S+): )?error\[(SB\d{4}(?:\|SB\d{4})*)\]\n\z/

  Result = Struct.new(:ok, :output, :baked, :error)

  Case = Struct.new(:path) do
    def name = path.delete_prefix("#{DIR}/")
    def src = @src ||= File.read(path)
    def header(key) = src[/^# bake-#{key}:[ \t]*(.*)$/, 1]
    def baked = header("baked")&.split
    def flags = header("flags").to_s.split
    def env = header("env").to_s.split.to_h { |kv| kv.split("=", 2) }

    def impl(which)
      h = header("impl-#{which}") or return nil
      kind, reason = h.split(" ", 2)
      [kind.to_sym, reason]
    end

    def expected(which)
      [".#{which}.expected", ".expected"].map { |s| path + s }.find { |f| File.file?(f) }.then { |f| File.read(f) }
    end

    def root
      d = File.dirname(path)
      d = File.dirname(d) until File.file?(File.join(d, "spin.toml")) || d == DIR
      d
    end
  end

  def self.cases(only = [])
    all = Dir[File.join(DIR, "**/*.rb.expected")].reject { |f| f.include?("/build/") }.map { |f| f.delete_suffix(".expected") }.sort
    all = all.select { |f| only.any? { |o| File.expand_path(o) == f } } unless only.empty?
    all.map { |f| Case.new(f) }
  end

  # Runs the case with spinel-bake: bake, compile both trees and compare.
  def self.run_m0(c, spinel, work)
    o, e, st = Open3.capture3(c.env, RbConfig.ruby, TOOL, "--spinel", spinel, "-o", work, "--check", c.path)
    baked = e[/^spinel-bake: baked (.*) into /, 1].to_s.split(", ")
    return Result.new(true, o, baked, nil) if st.success?
    line = (e.lines.find { |l| l.match?(/\Aspinel-bake: (?:\S+: )?error\[/) } || e.lines.last).to_s
    m = line.match(/\Aspinel-bake: (?:(\S+?): )?error\[(SB\d{4})\]/)
    Result.new(false, line, baked, m ? "#{[m[1], "error[#{m[2]}]"].compact.join(': ')}\n" : line)
  end

  # Runs the case with the spinel of the branch build-time-init: the
  # compiler bakes, with [bake] of spin.toml as flags.
  def self.run_core(c, spinel, work)
    cfg = SpinelBake::Config.read(File.join(c.root, "spin.toml"))
    flags = cfg[:inputs].map { |g| "--bake-input=#{g}" } + cfg[:allow].map { |a| "--bake-allow=#{a}" } + c.flags
    bin = File.join(work, "app")
    FileUtils.mkdir_p(work)
    rel = c.path.delete_prefix("#{c.root}/")
    o, e, st = Open3.capture3(c.env, spinel, rel, "-o", bin, *flags, chdir: c.root)
    baked = e.scan(/^spinel: bake: (\S+): /).flatten
    unless st.success?
      m = (o + e).match(/^spinel: (?:(\S+?): )?error\[(SB\d{4})\]/)
      return Result.new(false, o + e, baked, m ? "#{[m[1], "error[#{m[2]}]"].compact.join(': ')}\n" : (o + e).lines.first.to_s)
    end
    out, = Open3.capture3(bin, chdir: c.root)
    Result.new(true, out, baked, nil)
  end

  # [status, message]: status is :pass, :fail, :xfail or :skip.
  def self.judge(c, which, res)
    kind, reason = c.impl(which)
    return [:skip, reason] if kind == :skip
    want = c.expected(which)
    problems = []
    if (m = want.match(ERROR))
      if res.ok
        problems << "expected #{want.chomp}, but it baked"
      elsif which == :m0 || res.error.match?(ERROR)
        got = res.error.match(ERROR)
        same = got && m[2].split("|").include?(got[2]) && (m[1].nil? || got[1] == m[1])
        problems << "--- want\n#{want}--- got\n#{res.error}" unless same
      end
    elsif !res.ok
      problems << "--- want\n#{want}--- got (an error)\n#{res.output}"
    else
      problems << "--- want\n#{want}--- got\n#{res.output}" unless res.output == want
      if c.baked && c.baked.sort != res.baked.sort
        problems << "baked: want #{c.baked.sort.join(' ')}, got #{res.baked.sort.join(' ')}"
      end
    end
    problems << "the case bakes, so it lists its constants with # bake-baked:" if !m && res.ok && c.baked.nil?
    if kind == :xfail
      problems.empty? ? [:fail, "XPASS (#{reason}): remove its # bake-impl-#{which}: line"] : [:xfail, reason]
    else
      problems.empty? ? [:pass, nil] : [:fail, problems.join("\n")]
    end
  end

  # Runs the cases and prints a line for each. Returns the number of
  # failures.
  def self.main(which, spinel, only = [], out: $stdout)
    work = Dir.mktmpdir("spinel-bake-conformance")
    counts = Hash.new(0)
    if which == :core && !(core = ENV["SPINEL_CORE_SRC"].to_s).empty?
      ours = File.expand_path("../../lib/spinel_bake/guard.c", __dir__)
      theirs = File.join(core, "lib/spinel_bake_guard.c")
      same = File.file?(theirs) && File.binread(theirs) == File.binread(ours)
      counts[same ? :pass : :fail] += 1
      out.puts "#{same ? 'ok  ' : 'FAIL'} the guard: #{theirs} #{same ? 'is' : 'is not'} lib/spinel_bake/guard.c"
    end
    cases(only).each_with_index do |c, i|
      res = c.impl(which)&.first == :skip ? nil : send("run_#{which}", c, spinel, File.join(work, i.to_s))
      status, msg = res ? judge(c, which, res) : [:skip, c.impl(which)[1]]
      counts[status] += 1
      tag = { pass: "ok  ", fail: "FAIL", xfail: "xfail", skip: "skip" }[status]
      out.puts "#{tag} #{c.name}#{msg && status != :fail ? " (#{msg})" : ''}"
      out.puts msg if status == :fail
    end
    out.puts "conformance #{which}: #{counts[:pass]} passed, #{counts[:fail]} failed, " \
             "#{counts[:xfail]} xfail, #{counts[:skip]} skipped"
    counts[:fail]
  ensure
    FileUtils.rm_rf(work) if work
  end
end

if $PROGRAM_NAME == __FILE__
  which = :m0
  spinel = ENV["SPINEL"] || "spinel"
  only = []
  ARGV.each do |a|
    case a
    when /\A--impl=(m0|core)\z/ then which = Regexp.last_match(1).to_sym
    when /\A--spinel=(.+)\z/ then spinel = Regexp.last_match(1).include?("/") ? File.expand_path(Regexp.last_match(1)) : Regexp.last_match(1)
    else only << a
    end
  end
  exit(Conformance.main(which, spinel, only).zero?)
end
