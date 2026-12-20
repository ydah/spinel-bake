# frozen_string_literal: true

# spinel-bake: compute the constants marked `# spinel: bake` at build time
# and write a copy of the source tree with their values in place of the
# right sides. See README.md and docs/spec.md.

require "fileutils"
require "open3"
require "pathname"
require "rbconfig"
require "tmpdir"
require "json"

module SpinelBake
  require_relative "spinel_bake/version"
  require_relative "spinel_bake/diagnostic"
  require_relative "spinel_bake/config"
  require_relative "spinel_bake/toolchain"
  require_relative "spinel_bake/sources"
  require_relative "spinel_bake/marks"
  require_relative "spinel_bake/lint"
  require_relative "spinel_bake/guard"
  require_relative "spinel_bake/snapshot"
  require_relative "spinel_bake/cache"
  require_relative "spinel_bake/oracle"
  require_relative "spinel_bake/stage0"
  require_relative "spinel_bake/emit"
  require_relative "spinel_bake/tree"
  require_relative "spinel_bake/cli"

  # The root of the project of a file in `dir`: the nearest directory
  # above it with spin.toml, or else `dir`.
  def self.find_root(dir)
    d = dir
    loop do
      return d if File.file?(File.join(d, "spin.toml"))
      up = File.dirname(d)
      return dir if up == d
      d = up
    end
  end

  class Project
    attr_reader :root, :entry, :work

    def initialize(entry, work: nil, spinel: nil, ruby: nil, int_overflow: nil, spinel_flags: [], mode: nil,
                   log: $stderr)
      raise Error.new("no such file: #{entry}", code: "SB0404") unless File.file?(entry)
      @entry = File.realpath(entry)
      @root = find_root(File.dirname(@entry))
      # Real paths: spinel resolves require_relative from the real path.
      @work = File.expand_path(work || File.join(@root, "build/bake"))
      FileUtils.mkdir_p(@work)
      @work = File.realpath(@work)
      cfg = Config.read(File.join(@root, "spin.toml"))
      @inputs = cfg[:inputs]
      @allow = cfg[:allow]
      @mode = mode || cfg[:mode]
      unless Config::MODES.include?(@mode)
        raise Error.new("--mode: `#{@mode}` is not one of #{Config::MODES.join(', ')}", code: "SB0401")
      end
      flags = [*(int_overflow ? ["--int-overflow=#{int_overflow}"] : []), *spinel_flags]
      @tc = Toolchain.new(spinel: spinel || ENV["SPINEL"] || "spinel", ruby: ruby || RbConfig.ruby, flags: flags)
      @tc.use_spin(@root) if cfg[:package]
      @log = log.is_a?(Diagnostic::Reporter) ? log : Diagnostic::Reporter.new(log)
      @allow.grep(/\AENV:.*(?:TOKEN|SECRET|PASSWORD|KEY)/i).each do |a|
        @log.warn("SB0214", "[bake] allow has #{a}: its value is baked into the program", file: "spin.toml")
      end
      @src = Sources.new(@root)
      # Each run has its own directory: two bakes of one project at once
      # do not write over each other.
      FileUtils.mkdir_p(File.join(@work, "run"))
      @run = Dir.mktmpdir("run-", File.join(@work, "run"))
    end

    # Puts the baked tree of this run in place of work/baked and removes
    # the directory of the run. A failed run leaves its directory to look at.
    def close(ok: true)
      if File.directory?(run_baked)
        Cache.locked(@work, "baked") do
          FileUtils.rm_rf(baked_root)
          File.rename(run_baked, baked_root)
        end
      end
      FileUtils.rm_rf(@run) if ok
    end

    # Finds the marks, runs stage 0 and writes the baked tree. Returns the
    # baked constants.
    def bake
      consts, marked, stage0_files = marks
      Lint.check(@src, stage0_files, consts, @allow, @log)
      values = stage0.values(consts, marked, stage0_files)
      planner = Emit::Planner.new(mode: @mode, wasm32: @tc.flags.any? { |f| f.start_with?("--target=wasm32") })
      plans = consts.to_h { |c| [c, at(c) { planner.plan(c, values[c], indent(c)) }] }
      Tree.copy(@root, run_baked, skip_dirs) { |r| input?(r) }
      Tree.write(@src, run_baked, plans.transform_values(&:code))
      plans = check_kinds(plans, values, planner)
      plans.each { |c, pl| @log.puts "spinel-bake: #{c.name}: #{pl.form}, #{pl.shape}" }
      consts
    end

    # Whether a bake now would find stage 0 in the cache (Stage0#status).
    def cache_status = stage0.status(*marks)

    # Compiles the original and the baked tree, runs both and CRuby on
    # both, and compares. Returns the common output.
    def check(args = [])
      baked_entry = File.join(run_baked, rel(@entry))
      runs = {
        "spinel, original" => [@tc.compile(@entry, File.join(@run, "orig")), @root],
        "spinel, baked" => [@tc.compile(baked_entry, File.join(@run, "app")), run_baked],
        # spinel freezes each String literal, as this flag does.
        "CRuby, original" => [[@tc.ruby, "--enable-frozen-string-literal", @entry], @root],
        "CRuby, baked" => [[@tc.ruby, "--enable-frozen-string-literal", baked_entry], run_baked]
      }
      outs = runs.transform_values { |(cmd, dir)| capture(*Array(cmd), *args, chdir: dir) }
      ref = outs["spinel, baked"]
      outs.each do |who, out|
        next if out == ref
        raise Error.new("the output of #{who} differs from the baked binary\n" \
                        "--- #{who}\n#{out[0]}--- spinel, baked\n#{ref[0]}", code: "SB0501")
      end
      ref[0]
    end

    # Times each constant assignment of one run, with the guard recording
    # what each reads of the build machine. Returns [constant, ms, why not]
    # for each; a candidate has no why.
    def suggest(args = [], min_ms: 1.0)
      dst = File.join(@run, "suggest")
      Tree.copy(@root, dst, skip_dirs)
      files = @src.load_order(@entry)
      consts = files.flat_map { |f| @src.top_consts(f) }
      ids = consts.each_with_index.to_h { |c, i| [c.node, i] }.compare_by_identity
      files.each do |file|
        text = File.binread(file)
        cs = consts.select { |c| c.file == file }
        cs.sort_by { |c| -c.node.location.start_offset }.each do |c|
          loc = c.node.location
          text.insert(loc.end_offset,
                      "; $stderr.puts(\"spinel-bake-time #{c.name} \" + " \
                      "(Process.clock_gettime(Process::CLOCK_MONOTONIC) - $spinel_bake_t0).to_s); " \
                      "File.exist?(#{"#{Guard::MAGIC}end".inspect})")
          text.insert(loc.start_offset, "File.exist?(#{"#{Guard::MAGIC}const/#{ids[c.node]}".inspect}); " \
                                        "$spinel_bake_t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC); ")
        end
        if file == @entry && (first = Marks.stmts(@src.tree(file).value.statements).first)
          text.insert(first.location.start_offset, "File.exist?(#{"#{Guard::MAGIC}arm".inspect}); ")
        end
        File.binwrite(File.join(dst, rel(file)), text)
      end
      guard = Guard.object(@work, @tc.cc)
      bin = @tc.compile(File.join(dst, rel(@entry)), File.join(@run, "suggest.bin"), "--link", guard)
      env = Guard.env(mode: "record", root: dst, inputs: @inputs.map { |g| File.join(dst, g) }, allow: @allow)
      _out, err, = Open3.capture3(env, bin, *args, chdir: @root)
      times = err.scan(/^spinel-bake-time (\S+) (\S+)$/).to_h { |n, t| [n, t.to_f * 1000] }
      reads = Guard.parse(err)[0].group_by(&:slot)
      rows = consts.map do |c|
        hit = reads[ids[c.node]]&.first
        why = reason_not(c) || (hit && "reads #{hit.what == 'getenv' ? "ENV #{hit.detail}" : hit.what} (#{hit.code})") ||
              (times[c.name].nil? && "not reached") || (times[c.name] < min_ms && "too fast")
        [c, times[c.name], why]
      end
      good, bad = rows.partition { |r| !r[2] }
      good.sort_by { |r| -r[1] } + bad
    end

    def suggest_text(rows)
      good, bad = rows.partition { |r| !r[2] }
      lines = ["candidates:"]
      good.each { |c, t, _| lines << format("  %10.3f ms  %s  %s", t, c.name, where(c)) }
      lines << "  (none)" if good.empty?
      lines << "not candidates:"
      bad.each { |c, t, why| lines << format("  %10s     %s  %s: %s", t ? format("%.3f ms", t) : "-", c.name, where(c), why) }
      lines.join("\n") + "\n"
    end

    def suggest_json(rows)
      rows.map do |c, t, why|
        JSON.generate({ "name" => c.name, "file" => rel(c.file), "line" => c.line, "ms" => t&.round(3),
                        "candidate" => !why, "reason" => why || nil }.compact)
      end.join("\n") + "\n"
    end

    # Puts the mark on each candidate, bakes and checks. When the bake or
    # the check fails, the files are put back as they were. Returns the
    # constants marked.
    def apply(rows, args = [])
      good = rows.reject { |r| r[2] }.map(&:first)
      return [] if good.empty?
      old = good.map(&:file).uniq.to_h { |f| [f, File.binread(f)] }
      good.group_by(&:file).each do |file, cs|
        lines = old[file].lines
        cs.sort_by { |c| -c.line }.each do |c|
          lines.insert(c.line - 1, "#{indent(c)}# spinel: bake\n")
        end
        File.binwrite(file, lines.join)
      end
      begin
        @src = Sources.new(@root)
        bake
        check(args)
      rescue StandardError
        old.each { |f, text| File.binwrite(f, text) }
        @log.puts "spinel-bake: --apply: the marks are taken back"
        raise
      end
      good
    end

    private

    def find_root(dir) = SpinelBake.find_root(dir)

    # The marked constants, their files, and the files of stage 0.
    def marks
      files = @src.load_order(@entry)
      consts = files.flat_map { |f| Marks.marked(@src, f) }
      raise Error.new("no constant has the mark `# spinel: bake`", code: "SB0101") if consts.empty?
      marked = consts.map(&:file).uniq
      if (out = marked.find { |f| !f.start_with?("#{@root}/") })
        raise Error.new("the file of a baked constant must be under the root of the project",
                        code: "SB0105", file: rel(out))
      end
      marked.each { |f| Marks.check_definitions(@src, f) }
      [consts, marked, marked.flat_map { |f| @src.load_order(f) }.uniq]
    end

    def rel(path) = @src.rel(path)
    def where(c) = "#{rel(c.file)}:#{c.line}"
    def baked_root = File.join(@work, "baked")
    def run_baked = File.join(@run, "baked")

    # The directories of the root that are not the project: build, .git,
    # and the work directory.
    def skip_dirs
      work = @work.start_with?("#{@root}/") ? [rel(@work)] : []
      ["build", ".git", *work]
    end

    def stage0
      Stage0.new(src: @src, root: @root, entry: @entry, run: @run, work: @work, tc: @tc, allow: @allow,
                 inputs: @inputs, inputs_files: inputs_files, log: @log)
    end

    # Runs the block and puts the place of `c` on an error that has none.
    def at(c)
      yield
    rescue Error => e
      raise if e.file || !e.code
      raise Error.new(e.text, code: e.code, file: rel(c.file), line: c.line, hint: e.hint)
    end

    def indent(c) = " " * c.node.location.start_column

    # A packed constant must keep the kind that spinel gives the constant
    # of the original source (spinel --emit-types): a wider one makes the
    # code that reads it box the values. A small value goes back to a
    # literal; a big one stops with both kinds.
    def check_kinds(plans, values, planner)
      packed = plans.select { |_, pl| pl.form == :packed }
      return plans if packed.empty?
      want = kinds(@entry, @root)
      got = kinds(File.join(run_baked, rel(@entry)), run_baked)
      back = {}
      packed.each_key do |c|
        w = want[[rel(c.file), c.name]]
        g = got[[rel(c.file), c.name]]
        next if w.nil? || g == w || w.start_with?("poly")
        if Emit.items(Marshal.load(values[c].bytes)) < Emit::LITERAL_MAX_ITEMS
          back[c] = at(c) { planner.literal(c, values[c], indent(c)) }
        else
          raise Error.new("#{c.name}: the packed form gives the constant the kind #{g}, the original #{w}",
                          code: "SB0305", file: rel(c.file), line: c.line)
        end
      end
      return plans if back.empty?
      plans = plans.merge(back)
      Tree.write(@src, run_baked, plans.transform_values(&:code))
      plans
    end

    # The kinds that spinel --emit-types gives the constant assignments of
    # the program of `entry`: [file, full name] => kind.
    def kinds(entry, base)
      json = File.join(@run, "types-#{File.basename(base)}.json")
      @tc.compile(entry, json, "--emit-types")
      src = Sources.new(base)
      by_file = JSON.parse(File.read(json))["types"].select { |t| t["kind"] == "ConstantWriteNode" }
                    .group_by { |t| File.expand_path(t["file"]) }
      by_file.each_with_object({}) do |(file, ts), out|
        next unless file.start_with?("#{base}/")
        at = ts.to_h { |t| [[t["line"], t["name"]], t["type"]] }
        src.top_consts(file).each do |c|
          kind = at[[c.line, c.name.split("::").last]]
          out[[src.rel(file), c.name]] = kind if kind
        end
      end
    end

    # Why `c` is not a candidate for a mark, or nil.
    def reason_not(c)
      return "already marked" if Marks.marked(@src, c.file).any? { |m| m.node.equal?(c.node) }
      Marks.check_definitions(@src, c.file)
      hit = Lint.hits(c.node.value, @allow).find { |_, what| Lint::ARGS.include?(what) }
      hit && "reads #{hit[1]}"
    rescue Error => e
      e.code ? "#{[e.file, e.line].compact.join(':')}: #{e.text} (#{e.code})" : e.message
    end

    # The files the globs of [bake] inputs name; a directory stands for the
    # files under it.
    def inputs_files
      @inputs_files ||= @inputs.flat_map { |g| Dir.glob(g, base: @root) }.flat_map do |f|
        path = File.expand_path(f, @root)
        File.directory?(path) ? Dir.glob("**/*", File::FNM_DOTMATCH, base: path).map { |r| File.join(path, r) } : [path]
      end.select { |f| File.file?(f) }.sort.uniq
    end

    def input?(relpath) = inputs_files.include?(File.join(@root, relpath))

    def capture(*cmd, chdir: Dir.pwd)
      o, e, st = Open3.capture3(*cmd, chdir: chdir)
      [o, e, st.exitstatus]
    end
  end
end
