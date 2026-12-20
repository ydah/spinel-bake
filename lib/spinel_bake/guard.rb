# frozen_string_literal: true

require "fileutils"
require "open3"
require "set"

module SpinelBake
  # The guard of stage 0: guard.c, built into an object that spinel links
  # into stage 0 (--link), and the lines it writes.
  module Guard
    SOURCE = File.join(__dir__, "guard.c")
    MAGIC = "/__spinel_bake_guard__/"
    EXIT = 86
    Hit = Struct.new(:code, :slot, :what, :detail)

    def self.sha = Toolchain.sha(SOURCE)

    # The object of guard.c for the C compiler `cc`, built once in `work`.
    def self.object(work, cc)
      obj = File.join(work, "guard", "#{sha.delete_prefix('sha256:')[0, 16]}-#{File.basename(cc)}.o")
      return obj if File.file?(obj)
      FileUtils.mkdir_p(File.dirname(obj))
      tmp = "#{obj}.#{Process.pid}.tmp"
      _o, e, st = Open3.capture3(cc, "-c", "-O2", "-fPIC", "-o", tmp, SOURCE)
      raise Error.new("the guard did not build with #{cc}: #{e.lines.first&.chomp}", code: "SB0406") unless st.success?
      File.rename(tmp, obj)
      obj
    rescue Errno::ENOENT
      raise Error.new("no such program: #{cc}", code: "SB0403")
    end

    # The environment of stage 0: the variables of [bake] allow and those
    # that start with SPINEL_, and the settings of the guard. Nothing else:
    # ENV.to_h reads the environment without getenv.
    def self.env(mode:, root:, inputs:, allow:, out: nil)
      env = ENV.select { |k, _| k.start_with?("SPINEL_") && !k.start_with?("SPINEL_BAKE_GUARD_") }
      allow.each do |a|
        name = a.delete_prefix("ENV:")
        env[name] = ENV[name] if name != a && ENV.key?(name)
      end
      env.merge(
        "SPINEL_BAKE_GUARD_MODE" => mode,
        "SPINEL_BAKE_GUARD_ROOT" => root,
        "SPINEL_BAKE_GUARD_INPUTS" => inputs.join("\n"),
        "SPINEL_BAKE_GUARD_ALLOW" => allow.join(","),
        "SPINEL_BAKE_GUARD_OUT" => out.to_s
      )
    end

    # The lines of the guard in `err`: the reads it stopped or recorded,
    # the constants (their slots) that used an allowed time or random
    # number, and the other lines.
    def self.parse(err)
      hits = []
      used = Set.new
      rest = +""
      err.each_line do |l|
        case l
        when /\Aspinel-bake-guard: used (-?\d+) (\w+)$/
          used << Regexp.last_match(1).to_i
        when /\Aspinel-bake-guard: (SB\d{4}) (-?\d+) (\S+) (.*)$/
          hits << Hit.new(Regexp.last_match(1), Regexp.last_match(2).to_i, Regexp.last_match(3), Regexp.last_match(4))
        else
          rest << l
        end
      end
      [hits, used, rest]
    end
  end
end
