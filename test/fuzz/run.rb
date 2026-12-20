# frozen_string_literal: true

# The differential fuzz of the bake: for each seed, a random value (shared
# parts, cycles, frozen and unfrozen objects, now and then a big one) is
# built by a method of a file of definitions and baked in each mode. The
# check of spinel-bake runs the original and the baked tree under spinel
# and CRuby and compares what they print: the value, the frozen? flag of
# each object, and which objects are the same.
#
#   ruby test/fuzz/run.rb SPINEL [--seeds N] [--start S] [--modes auto,literal,packed,marshal]
#
# A seed fails on a difference (SB0501) or a disagreement of the oracle
# (SB0502, SB0503). A program that spinel does not build or runs unlike
# CRuby before any bake, and a value that a forced mode cannot write
# (SB0302, SB0303, SB0307), are skipped. The
# program of a failed seed is printed. SPINEL_GC_STRESS=2 and
# SPINEL_GC_VERIFY=1 in the environment reach every run of spinel's
# programs, stage 0 too.

require "open3"
require "fileutils"
require "tmpdir"
require "optparse"

module Fuzz
  TOOL = File.expand_path("../../bin/spinel-bake", __dir__)
  SKIP = %w[SB0302 SB0303 SB0307 SB0402].freeze

  # Writes the statements of a method that builds a random value.
  class Gen
    def initialize(seed)
      @r = Random.new(seed)
      @lines = []
      @vars = []
    end

    def method_body
      top = @r.rand < 0.15 ? big : expr(0)
      [*@lines, top]
    end

    private

    def pick(list) = list[@r.rand(list.size)]

    def big
      n = pick([4096, 5000, 9000])
      pick([
             "(0...#{n}).map { |i| i * #{@r.rand(1..99)} - #{@r.rand(10_000)} }.freeze",
             "(0...#{n}).map { |i| i / #{pick([2.0, 8.0, 3.0])} }",
             "(0...#{n}).map { |i| \"s\#{i}#{pick(['', 'é', 'xy'])}\" }.freeze",
             "(0...#{n}).to_h { |i| [\"k\#{i}\", i * #{@r.rand(1..9)}] }.freeze",
             "(0...#{n}).to_h { |i| [\"k\#{i}\", \"v\#{i % 7}\"] }"
           ])
    end

    def leaf
      case @r.rand(7)
      when 0 then @r.rand(-1000..1000).to_s
      when 1 then pick(["#{2**40 + @r.rand(1000)}", "-#{2**62 - @r.rand(1000)}"])
      when 2 then pick(%w[0.5 -1.25 1.0e+100 3.0 0.1])
      when 3 then pick(['"a"', '""', '"é"', '+"m"', '"x\ty"'])
      when 4 then pick(%w[:s :t])
      when 5 then pick(%w[nil true false])
      else "(1..#{@r.rand(5)})"
      end
    end

    def expr(depth)
      return leaf if depth >= 3
      case @r.rand(10)
      when 0..3 then leaf
      when 4 then @vars.empty? ? leaf : pick(@vars)
      else container(depth)
      end
    end

    def key
      pick([-> { "\"k#{@r.rand(20)}\"" }, -> { @r.rand(20).to_s }, -> { pick(%w[:a :b :c]) }]).call
    end

    def container(depth)
      if @r.rand(2).zero?
        elems = Array.new(@r.rand(0..4)) { expr(depth + 1) }
        name = "v#{@vars.size}"
        @lines << "#{name} = [#{elems.join(', ')}]"
        @lines << "#{name} << #{name}" if @r.rand < 0.1
      else
        pairs = Array.new(@r.rand(0..4)) { [key, expr(depth + 1)] }.uniq(&:first)
        name = "v#{@vars.size}"
        @lines << "#{name} = {#{pairs.map { |k, v| "#{k} => #{v}" }.join(', ')}}"
      end
      @lines << "#{name}.freeze" if @r.rand < 0.4
      @vars << name
      name
    end
  end

  # The program of a seed: lib/v.rb with the marked constant, app.rb that
  # prints it.
  def self.write(dir, seed)
    body = Gen.new(seed).method_body
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "spin.toml"), "[bake]\ninputs = []\n")
    File.write(File.join(dir, "lib/v.rb"), <<~RUBY)
      module V
        def self.make
      #{body.map { |l| "    #{l}" }.join("\n")}
        end

        # spinel: bake
        X = make
      end
    RUBY
    File.write(File.join(dir, "app.rb"), <<~'RUBY')
      require_relative "lib/v"

      # The frozen? flag of each object, and for each Array and Hash the
      # index of the first visit of the same object.
      def walk(v, out, seen)
        if v.is_a?(Array) || v.is_a?(Hash)
          if seen[v.object_id]
            out << "@" << seen[v.object_id].to_s << " "
            return out
          end
          seen[v.object_id] = seen.size
        end
        out << (v.frozen? ? "1" : "0")
        if v.is_a?(Array)
          v.each { |e| walk(e, out, seen) }
        elsif v.is_a?(Hash)
          v.each { |k, x| walk(k, out, seen); walk(x, out, seen) }
        end
        out
      end

      p V::X
      puts walk(V::X, +"", {})
    RUBY
  end

  # Whether the program, not baked, prints the same under spinel and
  # CRuby. When it does not, a difference is spinel's, not the bake's.
  def self.same_without_bake?(spinel, dir)
    app = File.join(dir, "app.rb")
    bin = File.join(dir, "plain")
    _, _, st = Open3.capture3(spinel, app, "-o", bin)
    return false unless st.success?
    a, _, sa = Open3.capture3(bin, chdir: dir)
    b, _, sb = Open3.capture3(RbConfig.ruby, "--enable-frozen-string-literal", app, chdir: dir)
    sa.success? && sb.success? && a == b
  end

  def self.main(argv)
    seeds = 20
    start = 1
    modes = %w[auto literal packed marshal]
    spinel = nil
    OptionParser.new do |o|
      o.on("--seeds N", Integer) { |v| seeds = v }
      o.on("--start S", Integer) { |v| start = v }
      o.on("--modes LIST") { |v| modes = v.split(",") }
    end.parse!(argv).then { |rest| spinel = File.expand_path(rest.first || abort("usage: run.rb SPINEL")) }
    count = Hash.new(0)
    failed = []
    (start...(start + seeds)).each do |seed|
      Dir.mktmpdir("spinel-bake-fuzz") do |dir|
        write(dir, seed)
        unless same_without_bake?(spinel, dir)
          count[:spinel] += 1
          next
        end
        modes.each do |mode|
          _o, e, st = Open3.capture3(RbConfig.ruby, TOOL, "check", "--spinel", spinel, "--mode", mode,
                                     File.join(dir, "app.rb"))
          code = e[/error\[(SB\d{4})\]/, 1]
          result = if st.success? then :pass
                   elsif SKIP.include?(code) then :skip
                   else :fail
                   end
          count[result] += 1
          next unless result == :fail
          failed << "#{seed}/#{mode}"
          puts "FAIL seed #{seed}, --mode #{mode}: #{e.lines.grep(/error/).first&.strip || e.lines.last}"
          puts File.read(File.join(dir, "lib/v.rb"))
        end
      end
    end
    puts "fuzz: #{count[:pass]} passed, #{count[:fail]} failed, #{count[:skip]} skipped; " \
         "#{count[:spinel]} seeds where spinel and CRuby differ without a bake " \
         "(seeds #{start}..#{start + seeds - 1}, modes #{modes.join(',')})"
    puts "failed: #{failed.join(' ')}" unless failed.empty?
    failed.empty?
  end
end

exit(Fuzz.main(ARGV.dup)) if $PROGRAM_NAME == __FILE__
