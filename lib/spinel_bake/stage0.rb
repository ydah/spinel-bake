# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "pathname"

module SpinelBake
  # Stage 0: the program that computes the baked constants and writes each
  # with Marshal.dump. It runs on a snapshot of the project, linked with
  # the guard, twice, and under CRuby (the oracle).
  class Stage0
    # The bytes of Marshal.dump of a value, and the frozen? flags of its walk.
    Value = Struct.new(:bytes, :frozen)

    ENTRY = "__spinel_bake_stage0.rb"

    # Stage 0 writes, for each value, the frozen? flag of each object in
    # the order of a walk: the object, then the elements of an Array, or
    # the key and the value of each pair of a Hash. An Array or a Hash met
    # again is skipped, so a cycle ends.
    FROZEN_WALK = <<~RUBY
      def __spinel_bake_frozen(v, out, seen)
        if v.is_a?(Array) || v.is_a?(Hash)
          return out if seen[v.object_id]
          seen[v.object_id] = true
        end
        out << (v.frozen? ? "1" : "0")
        if v.is_a?(Array)
          v.each { |e| __spinel_bake_frozen(e, out, seen) }
        elsif v.is_a?(Hash)
          v.each { |k, x| __spinel_bake_frozen(k, out, seen); __spinel_bake_frozen(x, out, seen) }
        end
        out
      end
    RUBY

    READS = {
      "SB0202" => "the environment variable %<detail>s",
      "SB0203" => "the time (%<what>s)",
      "SB0204" => "random numbers (%<what>s)",
      "SB0205" => "the working or home directory (%<what>s)",
      "SB0207" => "the name of the host (%<what>s)",
      "SB0209" => "the network (%<what>s)"
    }.freeze

    def initialize(src:, root:, entry:, run:, work:, tc:, allow:, inputs:, inputs_files:, log:)
      @src = src
      @root = root
      @entry = entry
      @run = run
      @work = work
      @tc = tc
      @allow = allow
      @inputs = inputs
      @inputs_files = inputs_files
      @log = log
      @cache = Cache.new(work)
    end

    def rel(path) = @src.rel(path)

    # The values of `consts`, from the cache or from a run of stage 0.
    def values(consts, marked, files)
      slots, snap, manifest = prepare(consts, marked, files)
      cached, hit = @cache.fetch(manifest, rel(@entry)) do
        old = @cache.last(rel(@entry))
        @log.puts "spinel-bake: stage 0: not cached (#{old ? "changed: #{Cache.diff(old, manifest).join(', ')}" : 'no earlier bake'})"
        build_and_run(consts, slots, snap)
      end
      @log.puts "spinel-bake: stage 0: cached (#{Cache.key(manifest)[0, 12]})" if hit
      consts.each_with_index.to_h do |c, i|
        bytes = File.binread(File.join(cached, "#{i}.marshal"))
        # ponytail: finds the root and the snapshot in the bytes only, not
        # the home or another path of the build machine.
        if bytes.include?(@root) || bytes.include?(snap.dir)
          raise Error.new("#{c.name}: the value holds a path of the build machine",
                          code: "SB0211", file: rel(c.file), line: c.line)
        end
        [c, Value.new(bytes, File.read(File.join(cached, "#{i}.frozen")))]
      end
    end

    # Whether a bake now would find stage 0 in the cache: [key, hit, the
    # parts that changed since the last bake, or nil when there was none].
    def status(consts, marked, files)
      manifest = prepare(consts, marked, files)[2]
      key = Cache.key(manifest)
      old = @cache.last(rel(@entry))
      [key, File.directory?(@cache.entry(key)), old && Cache.diff(old, manifest)]
    end

    private

    # The snapshot, the source of stage 0 in it, and the manifest.
    def prepare(consts, marked, files)
      slots = files.flat_map { |f| @src.top_consts(f) }
      base = common_base([@root, *files])
      snap = Snapshot.new(@run, base: base, files: files, inputs: @inputs_files, slots: slots, src: @src)
      source = source(consts, marked, base)
      File.write(File.join(snap.dir, ENTRY), source)
      [slots, snap, manifest(consts, files, source)]
    end

    def manifest(consts, files, source)
      {
        "format" => Cache::FORMAT,
        "tool" => "spinel-bake #{VERSION}",
        "entry" => rel(@entry),
        "consts" => consts.map { |c| { "name" => c.name, "file" => rel(c.file), "line" => c.line } },
        "stage0" => "sha256:#{Digest::SHA256.hexdigest(source)}",
        "sources" => files.to_h { |f| [rel(f), Toolchain.sha(f)] },
        "inputs" => @inputs_files.to_h { |f| [rel(f), Toolchain.sha(f)] },
        "toolchain" => @tc.fingerprint(@entry),
        "flags" => @tc.flags,
        "allow" => @allow.sort,
        "guard" => Guard.sha,
        "oracle" => @tc.oracle
      }
    end

    def common_base(paths)
      dirs = paths.map { |p| File.directory?(p) ? p : File.dirname(p) }
      dirs.reduce do |a, b|
        a = File.dirname(a) until b == a || b.start_with?("#{a}/") || a == "/"
        a
      end
    end

    # The source of stage 0, at the root of the snapshot. It arms the guard
    # first: the start of the runtime is not checked.
    def source(consts, marked, base)
      req = marked.map { |f| "require_relative #{Pathname(f.delete_suffix('.rb')).relative_path_from(base).to_s.inspect}" }
      dump = consts.each_with_index.map do |c, i|
        # const_get reads a private constant too.
        *mod, name = c.name.split("::")
        v = "#{mod.empty? ? 'Object' : mod.join('::')}.const_get(:#{name})"
        "File.binwrite(File.join(out, \"#{i}.marshal\"), Marshal.dump(#{v}))\n" \
          "File.write(File.join(out, \"#{i}.frozen\"), __spinel_bake_frozen(#{v}, +\"\", {}))"
      end
      ["# Generated by spinel-bake: stage 0.", "File.exist?(#{"#{Guard::MAGIC}arm".inspect})", *req,
       FROZEN_WALK, "out = ARGV[0]", *dump].join("\n") + "\n"
    end

    # The globs of [bake] inputs in the snapshot: a directory ends with /.
    def guard_inputs(snap)
      top = snap.path(@root)
      @inputs.map do |g|
        abs = File.join(top, g)
        File.directory?(File.join(@root, g)) ? "#{abs.chomp('/')}/" : abs
      end
    end

    def build_and_run(consts, slots, snap)
      dir = File.join(@run, "stage0")
      cwd = File.join(dir, "cwd")
      FileUtils.mkdir_p(cwd)
      guard = Guard.object(@work, @tc.cc)
      bin = @tc.compile(File.join(snap.dir, ENTRY), File.join(dir, "bake0"), "--link", guard)
      globs = guard_inputs(snap)
      runs = %w[run1 run2].map do |r|
        out = File.join(dir, r)
        FileUtils.mkdir_p(out)
        env = Guard.env(mode: "refuse", root: snap.dir, inputs: globs, allow: @allow, out: out)
        o, e, st = Open3.capture3(env, bin, out, chdir: cwd, unsetenv_others: true)
        hits, used, rest = Guard.parse(e)
        raise read_error(hits.first, slots, snap) if hits.any?
        rest = strip(rest, snap)
        raise Error.new("stage 0 failed: #{rest}", code: "SB0212") unless st.success?
        (o + rest).each_line { |l| @log.puts "bake0: #{l}" } if r == "run1"
        File.write(File.join(out, "guard.log"), e.lines.grep(/\Aspinel-bake-guard: /).join)
        [out, used]
      end
      # A constant that read an allowed time or random number may differ.
      used = runs.map(&:last).reduce(:|)
      consts.each_with_index do |c, i|
        next if used.include?(slots.index { |s| s.node.equal?(c.node) })
        next if %w[marshal frozen].all? { |x| runs.map { |d, _| File.binread(File.join(d, "#{i}.#{x}")) }.uniq.size == 1 }
        raise Error.new("stage 0 gave two values for #{c.name} in two runs", code: "SB0210",
                                                                            file: rel(c.file), line: c.line)
      end
      cruby = File.join(dir, "cruby")
      FileUtils.mkdir_p(cruby)
      # The locale of CRuby tags the Strings of ENV: the oracle keeps the
      # caller's, or UTF-8, as Spinel's Strings are.
      env = Guard.env(mode: "record", root: snap.dir, inputs: globs, allow: @allow)
                 .merge(ENV.slice("LANG", "LC_ALL", "LC_CTYPE")).tap { |h| h["LANG"] ||= "C.UTF-8" }
      _o, e, st = Open3.capture3(env, @tc.ruby, "--enable-frozen-string-literal", File.join(snap.dir, ENTRY), cruby,
                                 chdir: cwd, unsetenv_others: true)
      unless st.success?
        e = strip(e, snap)
        raise Error.new("stage 0 failed under CRuby: #{e.lines.first&.chomp}\n#{e}", code: "SB0504")
      end
      Oracle.new(@root, @log).compare(consts, runs[0][0], cruby)
      runs[0][0]
    end

    def strip(text, snap) = text.gsub("#{snap.path(@root)}/", "").gsub("#{snap.dir}/", "").gsub("#{@root}/", "")

    def read_error(hit, slots, snap)
      c = hit.slot >= 0 ? slots[hit.slot] : nil
      who = c ? c.name : "a file of stage 0"
      detail = strip(hit.detail, snap)
      text = case [hit.code, hit.what]
             in ["SB0201", "write"] then "#{who}: stage 0 wrote #{detail}, out of its output directory"
             in ["SB0201", "opendir"] then "#{who}: stage 0 listed #{detail}, which is not an input directory"
             in ["SB0201", "open" | "fopen" | "freopen"] then "#{who}: stage 0 read #{detail}, which is not an input"
             in ["SB0201", _] then "#{who}: stage 0 read the attributes of #{detail} (#{hit.what}), which is not an input"
             in ["SB0208", _] then "#{who}: stage 0 ran a command (#{[hit.what, detail].join(' ').delete_suffix(' -')})"
             else "#{who}: stage 0 read #{format(READS.fetch(hit.code), what: hit.what, detail: detail)}"
             end
      hint = "add ENV:#{detail} to [bake] allow of spin.toml, or read it at run time" if hit.code == "SB0202"
      Error.new(text, code: hit.code, file: c && rel(c.file), line: c&.line, hint: hint)
    end
  end
end
