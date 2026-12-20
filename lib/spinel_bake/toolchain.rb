# frozen_string_literal: true

require "digest"
require "open3"
require "fileutils"
require "shellwords"

module SpinelBake
  # The programs a bake runs: spinel, its runtime, and the CRuby of the
  # oracle. Each is named in the key of the cache by its content, not only
  # by `spinel -v`, which stays the same when the runtime is built again.
  class Toolchain
    attr_reader :spinel, :ruby, :flags

    def initialize(spinel:, ruby:, flags: [])
      @spinel = spinel
      @ruby = ruby
      @flags = flags
      @spin = {}
    end

    # The flags of the packages of a spin project (spin.toml with
    # [package]): `spin flags` gives the flags, `spin flags --deps` the
    # files of the toolchain, and spin.lock pins the packages. All three go
    # into the key of the cache.
    def use_spin(root)
      spin = ENV["SPIN"] || [File.join(File.dirname(spinel_path), "spin")].find { |f| File.executable?(f) } || "spin"
      out = run_in(root, spin, "flags")
      deps = run_in(root, spin, "flags", "--deps").split
      @flags = [*@flags, *Shellwords.split(out)]
      lock = File.join(root, "spin.lock")
      @spin = {
        "flags" => out.strip,
        "lock" => File.file?(lock) ? Toolchain.sha(lock) : nil,
        "deps" => deps.select { |f| File.file?(f) }.to_h { |f| [f, Toolchain.sha(f)] }
      }
    end

    def version
      @version ||= run(@spinel, "-v").strip
    end

    # The file of the spinel command: a path, or a name on PATH.
    def spinel_path
      @spinel_path ||= begin
        path = if @spinel.include?("/")
                 @spinel
               else
                 ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |d| File.join(d, @spinel) }
                    .find { |f| File.file?(f) && File.executable?(f) }
               end
        raise Error.new("no such program: #{@spinel}", code: "SB0403") unless path && File.file?(path)
        File.realpath(path)
      end
    end

    # The files of spinel that change what it builds: the runtime archive
    # and the headers that `spinel --print-build` names for `src`.
    def deps(src)
      @deps ||= begin
        out = run(@spinel, src, "--print-build", *@flags)
        files = out.each_line.filter_map do |l|
          kind, path = l.chomp.split(" ", 2)
          case kind
          when "runtime" then [path]
          when "include" then Dir.glob(File.join(path, "*.h"))
          end
        end
        files.flatten.select { |f| File.file?(f) }.to_h { |f| [File.realpath(f), Toolchain.sha(f)] }.sort.to_h
      end
    end

    # The C compiler of spinel (--cc), which builds the guard too.
    def cc
      flag = @flags.find { |f| f.start_with?("--cc=") }
      flag ? flag.delete_prefix("--cc=") : ENV.fetch("CC", "cc")
    end

    # Compiles `src` to `out` with the flags of the toolchain and `extra`.
    def compile(src, out, *extra)
      FileUtils.mkdir_p(File.dirname(out))
      o, e, st = Open3.capture3(@spinel, src, "-o", out, *@flags, *extra)
      raise Error.new("spinel failed on #{src}\n#{o}#{e}", code: "SB0402") unless st.success?
      out
    rescue Errno::ENOENT, Errno::EACCES
      raise Error.new("no such program: #{@spinel}", code: "SB0403")
    end

    def oracle
      @oracle ||= run(@ruby, "-e", "print RUBY_DESCRIPTION")
    end

    # The part of the key of the cache that names the toolchain.
    def fingerprint(src)
      {
        "spinel_version" => version,
        "spinel" => Toolchain.sha(spinel_path),
        "deps" => deps(src),
        **(@spin.empty? ? {} : { "spin" => @spin })
      }
    end

    def self.sha(path) = "sha256:#{Digest::SHA256.file(path).hexdigest}"

    private

    def run_in(dir, *cmd)
      o, e, st = Open3.capture3(*cmd, chdir: dir)
      raise Error.new("#{cmd.join(' ')} failed: #{e.lines.first&.chomp}", code: "SB0405") unless st.success?
      o
    rescue Errno::ENOENT, Errno::EACCES
      raise Error.new("no such program: #{cmd.first}", code: "SB0403")
    end

    def run(*cmd)
      o, e, st = Open3.capture3(*cmd)
      raise Error.new("#{cmd.first} failed: #{e.lines.first&.chomp}", code: "SB0402") unless st.success?
      o
    rescue Errno::ENOENT, Errno::EACCES
      raise Error.new("no such program: #{cmd.first}", code: "SB0403")
    end
  end
end
