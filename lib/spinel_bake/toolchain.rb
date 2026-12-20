# frozen_string_literal: true

require "digest"
require "open3"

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

    def oracle
      @oracle ||= run(@ruby, "-e", "print RUBY_DESCRIPTION")
    end

    # The part of the key of the cache that names the toolchain.
    def fingerprint(src)
      {
        "spinel_version" => version,
        "spinel" => Toolchain.sha(spinel_path),
        "deps" => deps(src)
      }
    end

    def self.sha(path) = "sha256:#{Digest::SHA256.file(path).hexdigest}"

    private

    def run(*cmd)
      o, e, st = Open3.capture3(*cmd)
      raise Error.new("#{cmd.first} failed: #{e.lines.first&.chomp}", code: "SB0402") unless st.success?
      o
    rescue Errno::ENOENT, Errno::EACCES
      raise Error.new("no such program: #{cmd.first}", code: "SB0403")
    end
  end
end
