# frozen_string_literal: true

# spinel-bake: compute the constants marked `# spinel: bake` at build time
# and write a copy of the source tree with their values as Ruby literals.
# See README.md and docs/design.md.

require "prism"
require "fileutils"
require "digest"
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

  MARK = /\A#\s*spinel:\s*bake\s*\z/

  # Calls that a file of definitions may make at the top level.
  DEF_CALLS = %i[require require_relative attr attr_reader attr_writer attr_accessor
                 include extend prepend private public protected module_function
                 private_constant public_constant alias_method define_method
                 private_class_method public_class_method].freeze

  # Reads that make the value depend on the build machine (design, T3).
  ENV_CONSTS = { ENV: "ENV", ARGV: "ARGV", Random: "Random" }.freeze
  ENV_GVARS = { "$0": "$0", "$PROGRAM_NAME": "$PROGRAM_NAME", "$*": "$*" }.freeze
  READ_CODES = { "ENV" => "SB0202", "Time.now" => "SB0203", "rand" => "SB0204", "srand" => "SB0204",
                 "Random" => "SB0204", "Dir.pwd" => "SB0205", "Dir.getwd" => "SB0205", "Dir.home" => "SB0205",
                 "ARGV" => "SB0206", "$0" => "SB0206", "$PROGRAM_NAME" => "SB0206", "$*" => "SB0206" }.freeze

  Const = Struct.new(:name, :file, :node)

  # Stage 0 writes, for each value, the frozen? flag of each object in the
  # order of a walk: the object, then the elements of an Array, or the key
  # and the value of each pair of a Hash.
  FROZEN_WALK = <<~RUBY
    def __spinel_bake_frozen(v, out)
      out << (v.frozen? ? "1" : "0")
      if v.is_a?(Array)
        v.each { |e| __spinel_bake_frozen(e, out) }
      elsif v.is_a?(Hash)
        v.each { |k, x| __spinel_bake_frozen(k, out); __spinel_bake_frozen(x, out) }
      end
      out
    end
  RUBY

  class Project
    attr_reader :root, :entry, :work

    def initialize(entry, work: nil, spinel: nil, ruby: nil, int_overflow: nil, log: $stderr)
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
      @ruby = ruby || RbConfig.ruby
      flags = int_overflow ? ["--int-overflow=#{int_overflow}"] : []
      @tc = Toolchain.new(spinel: spinel || ENV["SPINEL"] || "spinel", ruby: @ruby, flags: flags)
      @log = log
      @trees = {}
      # Each run has its own directory: two bakes of one project at once
      # do not write over each other.
      FileUtils.mkdir_p(File.join(@work, "run"))
      @run = Dir.mktmpdir("run-", File.join(@work, "run"))
    end

    # Puts the baked tree of this run in place of work/baked and removes
    # the directory of the run. A failed run leaves its directory to look at.
    def close(ok: true)
      if File.directory?(run_baked)
        locked("baked") do
          FileUtils.rm_rf(baked_root)
          File.rename(run_baked, baked_root)
        end
      end
      FileUtils.rm_rf(@run) if ok
    end

    # T1-T6: find the marks, run stage 0, write the baked tree.
    # Returns the baked constants.
    def bake
      files = load_order(@entry)
      consts = files.flat_map { |f| marked_consts(f) }
      raise Error.new("no constant has the mark `# spinel: bake`", code: "SB0101") if consts.empty?
      marked = consts.map(&:file).uniq
      if (out = marked.find { |f| !f.start_with?("#{@root}/") })
        raise Error.new("the file of a baked constant must be under the root of the project",
                        code: "SB0105", file: rel(out))
      end
      marked.each { |f| check_definitions(f) }
      stage0_files = marked.flat_map { |f| load_order(f) }.uniq
      check_env(stage0_files, consts)
      values = stage0(consts, marked, stage0_files)
      write_baked(consts, values)
      consts
    end

    # T5: compile the original and the baked tree, run both and CRuby on
    # both, and compare. Returns the common output.
    def check(args = [])
      baked_entry = File.join(run_baked, rel(@entry))
      runs = {
        "spinel, original" => [compile(@entry, File.join(@run, "orig")), @root],
        "spinel, baked" => [compile(baked_entry, File.join(@run, "app")), run_baked],
        # spinel freezes each String literal, as this flag does.
        "CRuby, original" => [[@ruby, "--enable-frozen-string-literal", @entry], @root],
        "CRuby, baked" => [[@ruby, "--enable-frozen-string-literal", baked_entry], run_baked]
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

    # T9: time each constant assignment of one run, and list the constants
    # worth a mark.
    def suggest(args = [], min_ms: 1.0)
      dst = File.join(@run, "suggest")
      copy_tree(@root, dst, ["build", ".git"])
      consts = load_order(@entry).flat_map { |f| top_consts(f) }
      consts.group_by(&:file).each do |file, cs|
        src = File.binread(file)
        cs.sort_by { |c| -c.node.location.start_offset }.each do |c|
          loc = c.node.location
          src.insert(loc.end_offset,
                     "; $stderr.puts(\"spinel-bake-time #{c.name} \" + " \
                     "(Process.clock_gettime(Process::CLOCK_MONOTONIC) - $spinel_bake_t0).to_s)")
          src.insert(loc.start_offset, "$spinel_bake_t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC); ")
        end
        File.binwrite(File.join(dst, rel(file)), src)
      end
      bin = compile(File.join(dst, rel(@entry)), File.join(@run, "suggest.bin"))
      _out, err, = capture(bin, *args, chdir: @root)
      times = err.scan(/^spinel-bake-time (\S+) (\S+)$/).to_h { |n, t| [n, t.to_f * 1000] }
      rows = consts.map do |c|
        why = reason_not(c) || (times[c.name].nil? && "not reached") ||
              (times[c.name] < min_ms && "too fast")
        [c, times[c.name], why]
      end
      good, bad = rows.partition { |r| !r[2] }
      lines = ["candidates:"]
      good.sort_by { |r| -r[1] }.each { |c, t, _| lines << format("  %10.3f ms  %s  %s", t, c.name, where(c)) }
      lines << "  (none)" if good.empty?
      lines << "not candidates:"
      bad.each { |c, t, why| lines << format("  %10s     %s  %s: %s", t ? format("%.3f ms", t) : "-", c.name, where(c), why) }
      lines.join("\n") + "\n"
    end

    private

    def find_root(dir)
      d = dir
      loop do
        return d if File.file?(File.join(d, "spin.toml"))
        up = File.dirname(d)
        return dir if up == d
        d = up
      end
    end

    def rel(path) = Pathname(path).relative_path_from(@root).to_s
    def where(c) = "#{rel(c.file)}:#{c.node.location.start_line}"

    # Runs the block and puts the place of `c` on an error that has none.
    def at(c)
      yield
    rescue Error => e
      raise if e.file || !e.code
      raise Error.new(e.text, code: e.code, file: rel(c.file), line: c.node.location.start_line, hint: e.hint)
    end
    def baked_root = File.join(@work, "baked")
    def run_baked = File.join(@run, "baked")

    def tree(file)
      @trees[file] ||= begin
        res = Prism.parse_file(file)
        unless res.success?
          e = res.errors.first
          raise Error.new(e.message, code: "SB0107", file: rel(file), line: e.location.start_line)
        end
        res
      end
    end

    def walk(node, &blk)
      yield node
      node.compact_child_nodes.each { |c| walk(c, &blk) }
    end

    # The files that `file` loads with require_relative, depth first, each
    # after the files it loads, and `file` last.
    def load_order(file, seen = {}, out = [])
      return out if seen[file]
      seen[file] = true
      walk(tree(file).value) do |n|
        next unless n.is_a?(Prism::CallNode) && n.name == :require_relative && n.receiver.nil?
        arg = n.arguments&.arguments&.first
        next unless arg.is_a?(Prism::StringNode)
        dep = File.expand_path(arg.unescaped, File.dirname(file))
        dep += ".rb" unless dep.end_with?(".rb")
        load_order(dep, seen, out) if File.file?(dep)
      end
      out << file
    end

    # T1: the constants of `file` with the mark on the line before.
    def marked_consts(file)
      res = tree(file)
      marks = res.comments.select { |c| c.location.slice.strip.match?(MARK) }
      return [] if marks.empty?
      if (t = marks.find(&:trailing?))
        raise Error.new("`# spinel: bake` must be on a line of its own", code: "SB0102", file: rel(file), line: t.location.start_line)
      end
      lines = marks.map { |c| c.location.start_line }
      by_line = top_consts(file).to_h { |c| [c.node.location.start_line, c] }
      lines.map do |l|
        by_line[l + 1] or
          raise Error.new("`# spinel: bake` must come right before a constant assignment",
                          code: "SB0103", file: rel(file), line: l + 1)
      end
    end

    # The constant assignments of `file` outside methods, blocks and
    # singleton classes, but those under a path such as `self::`, which has
    # no name before it runs.
    def top_consts(file, node = tree(file).value, nest = [], out = [])
      case node
      when Prism::ModuleNode, Prism::ClassNode
        nest += [node.constant_path.full_name]
        top_consts(file, node.body, nest, out) if node.body
        return out
      when Prism::DefNode, Prism::BlockNode, Prism::LambdaNode, Prism::SingletonClassNode
        return out
      when Prism::ConstantWriteNode
        out << Const.new((nest + [node.name.to_s]).join("::"), file, node)
      when Prism::ConstantPathWriteNode
        out << Const.new((nest + [node.target.full_name]).join("::"), file, node)
      end
      node.compact_child_nodes.each { |c| top_consts(file, c, nest, out) }
      out
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      out
    end

    def stmts(node)
      return [] if node.nil?
      node.is_a?(Prism::StatementsNode) ? node.body : [node]
    end

    # T1: a file with a baked constant holds definitions only.
    def check_definitions(file)
      bad = first_non_def(stmts(tree(file).value.statements))
      return unless bad
      raise Error.new("not a definition", code: "SB0104", file: rel(file), line: bad.location.start_line)
    end

    def first_non_def(list)
      list.each do |s|
        case s
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          bad = first_non_def(stmts(s.body)) and return bad
        when Prism::DefNode, Prism::ConstantWriteNode, Prism::ConstantPathWriteNode, Prism::AliasMethodNode
          next
        when Prism::CallNode
          return s unless s.receiver.nil? && DEF_CALLS.include?(s.name)
        else
          return s
        end
      end
      nil
    end

    # Why `c` is not a candidate for a mark, or nil.
    def reason_not(c)
      check_definitions(c.file)
      hit = env_hits(c.node.value).first
      hit && "reads #{hit[1]}"
    rescue Error => e
      e.code ? "#{[e.file, e.line].compact.join(':')}: #{e.text} (#{e.code})" : e.message
    end

    # T3: refuse the values of the build machine in the files of stage 0.
    def check_env(files, consts)
      files.each do |file|
        env_hits(tree(file).value).each do |node, what|
          c = consts.find do |k|
            k.file == file && k.node.location.start_offset <= node.location.start_offset &&
              node.location.end_offset <= k.node.location.end_offset
          end
          who = c ? c.name : "a file of stage 0"
          raise Error.new("#{who} reads #{what} at build time", code: READ_CODES.fetch(what),
                                                                 file: rel(file), line: node.location.start_line)
        end
      end
    end

    def env_hits(root)
      hits = []
      ok = {}.compare_by_identity
      walk(root) do |n|
        next if ok[n]
        case n
        when Prism::CallNode
          r = n.receiver
          rname = r.is_a?(Prism::ConstantReadNode) ? r.name : nil
          if rname == :ENV && %i[[] fetch key?].include?(n.name)
            arg = n.arguments&.arguments&.first
            ok[r] = true if arg.is_a?(Prism::StringNode) && @allow.include?("ENV:#{arg.unescaped}")
          elsif rname == :Dir && %i[pwd getwd home].include?(n.name)
            hits << [n, "Dir.#{n.name}"]
          elsif rname == :Time && n.name == :now
            hits << [n, "Time.now"] unless @allow.include?("time")
          elsif (r.nil? || rname == :Kernel) && %i[rand srand].include?(n.name)
            hits << [n, n.name.to_s] unless @allow.include?("random")
          end
        when Prism::ConstantReadNode
          what = ENV_CONSTS[n.name] or next
          next if what == "Random" && @allow.include?("random")
          hits << [n, what]
        when Prism::GlobalVariableReadNode
          what = ENV_GVARS[n.name] and hits << [n, what]
        end
      end
      hits.sort_by { |n, _| n.location.start_offset }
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

    # T2, T3, T6, T8: build and run stage 0, check it, and load its values.
    def stage0(consts, marked, files)
      dir = File.join(@run, "stage0")
      FileUtils.mkdir_p(dir)
      src = bake0_source(consts, marked, dir)
      File.write(File.join(dir, "bake0.rb"), src)
      manifest = {
        "format" => 2,
        "tool" => "spinel-bake #{VERSION}",
        "consts" => consts.map { |c| { "name" => c.name, "file" => rel(c.file), "line" => c.node.location.start_line } },
        "stage0" => "sha256:#{Digest::SHA256.hexdigest(src)}",
        "sources" => files.to_h { |f| [rel(f), Toolchain.sha(f)] },
        "inputs" => inputs_files.to_h { |f| [rel(f), Toolchain.sha(f)] },
        "toolchain" => @tc.fingerprint(@entry),
        "flags" => @tc.flags,
        "allow" => @allow.sort,
        "oracle" => @tc.oracle
      }
      key = Digest::SHA256.hexdigest(JSON.generate(manifest))
      cache = File.join(@work, "cache", "v2", key)
      # A second bake of the same key waits for the first, then takes its
      # result.
      locked("cache-#{key}") do
        if File.directory?(cache)
          @log.puts "spinel-bake: stage 0: cached (#{key[0, 12]})"
        else
          run_stage0(dir, consts, cache, manifest)
        end
      end
      consts.each_with_index.to_h do |c, i|
        # ponytail: finds the root in the bytes only, not the home or another
        # path of the build machine.
        if File.binread(File.join(cache, "#{i}.marshal")).include?(@root)
          raise Error.new("#{c.name}: the value holds the path of the project on the build machine",
                          code: "SB0211", file: rel(c.file), line: c.node.location.start_line)
        end
        [c, [at(c) { load_value(cache, i, c.name) }, File.read(File.join(cache, "#{i}.frozen"))]]
      end
    end

    def bake0_source(consts, marked, dir)
      req = marked.map { |f| "require_relative #{Pathname(f.delete_suffix('.rb')).relative_path_from(dir).to_s.inspect}" }
      dump = consts.each_with_index.map do |c, i|
        # const_get reads a private constant too.
        *mod, base = c.name.split("::")
        v = "#{mod.empty? ? 'Object' : mod.join('::')}.const_get(:#{base})"
        "File.binwrite(File.join(out, \"#{i}.marshal\"), Marshal.dump(#{v}))\n" \
          "File.write(File.join(out, \"#{i}.frozen\"), __spinel_bake_frozen(#{v}, +\"\"))"
      end
      ["# Generated by spinel-bake: stage 0.", *req, FROZEN_WALK, "out = ARGV[0]", *dump].join("\n") + "\n"
    end

    def run_stage0(dir, consts, cache, manifest)
      bin = compile(File.join(dir, "bake0.rb"), File.join(dir, "bake0"))
      runs = %w[run1 run2].map do |r|
        out = File.join(dir, r)
        FileUtils.rm_rf(out)
        FileUtils.mkdir_p(out)
        o, e, st = Open3.capture3(bin, out, chdir: @root)
        e = e.gsub("#{@root}/", "")
        raise Error.new("stage 0 failed: #{e}", code: "SB0212") unless st.success?
        (o + e).each_line { |l| @log.puts "bake0: #{l}" } if r == "run1"
        out
      end
      unless @allow.include?("time") || @allow.include?("random")
        consts.each_index do |i|
          next if %w[marshal frozen].all? { |x| same_file?(runs, "#{i}.#{x}") }
          raise Error.new("stage 0 gave two values for #{consts[i].name} in two runs", code: "SB0210",
                          file: rel(consts[i].file), line: consts[i].node.location.start_line)
        end
      end
      oracle(dir, consts, runs[0])
      File.write(File.join(runs[0], "manifest.json"), JSON.pretty_generate(manifest) + "\n")
      FileUtils.mkdir_p(File.dirname(cache))
      FileUtils.rm_rf(cache)
      # One rename: a bake stopped here leaves no half cache.
      File.rename(runs[0], cache)
    end

    def load_value(dir, i, name)
      Marshal.load(File.binread(File.join(dir, "#{i}.marshal")))
    rescue ArgumentError, TypeError => e
      raise Error.new("#{name}: the value has no Ruby literal (#{e.message})", code: "SB0301")
    end

    def same_file?(dirs, name) = dirs.map { |d| File.binread(File.join(d, name)) }.uniq.size == 1

    # T6: compare the values of stage 0 under spinel with CRuby's.
    def oracle(dir, consts, spinel_out)
      out = File.join(dir, "cruby")
      FileUtils.rm_rf(out)
      FileUtils.mkdir_p(out)
      _o, e, st = Open3.capture3(@ruby, "--enable-frozen-string-literal", File.join(dir, "bake0.rb"), out, chdir: @root)
      raise Error.new("stage 0 failed under CRuby: #{e.lines.first&.chomp}\n#{e}", code: "SB0504") unless st.success?
      consts.each_index do |i|
        # The dumps of CRuby compare, as == does not: NaN, and 0.0 and -0.0.
        a, b = [spinel_out, out].map { |d| Marshal.dump(at(consts[i]) { load_value(d, i, consts[i].name) }) }
        fa, fb = [spinel_out, out].map { |d| File.read(File.join(d, "#{i}.frozen")) }
        next if a == b && fa == fb
        what = a == b ? "frozen? flags #{fa} and #{fb}" : "values"
        known = known_mismatch(consts[i].name)
        msg = "oracle: #{consts[i].name}: spinel and CRuby give different #{what}"
        raise Error.new(msg, code: a == b ? "SB0503" : "SB0502") unless known
        @log.puts "spinel-bake: #{msg} (known: #{known})"
      end
    end

    # oracle_known.txt of the root: `Name<TAB>reason` lines.
    def known_mismatch(name)
      path = File.join(@root, "oracle_known.txt")
      return nil unless File.file?(path)
      File.readlines(path, chomp: true).map { |l| l.split("\t", 2) }.find { |n, _| n == name }&.last
    end

    def compile(src, out)
      FileUtils.mkdir_p(File.dirname(out))
      cmd = [@tc.spinel, src, "-o", out, *@tc.flags]
      o, e, st = Open3.capture3(*cmd)
      raise Error.new("spinel failed on #{src}\n#{o}#{e}", code: "SB0402") unless st.success?
      out
    rescue Errno::ENOENT, Errno::EACCES
      raise Error.new("no such program: #{@tc.spinel}", code: "SB0403")
    end

    def capture(*cmd, chdir: Dir.pwd)
      o, e, st = Open3.capture3(*cmd, chdir: chdir)
      [o, e, st.exitstatus]
    end

    # T4: copy the tree and put the literals in place of the right sides.
    def write_baked(consts, values)
      copy_tree(@root, run_baked, ["build", ".git"], inputs: false)
      consts.group_by(&:file).each do |file, cs|
        src = File.binread(file)
        cs.sort_by { |c| -c.node.value.location.start_offset }.each do |c|
          v = c.node.value.location
          value, frozen = values[c]
          lit = at(c) { Literal.new(frozen, c.name).emit(value, " " * c.node.location.start_column) }
          # The body of a heredoc comes after the line of the value: it goes too.
          tail = heredoc_end(c.node.value)
          src[src.index("\n", v.end_offset) + 1...tail] = "" if tail > v.end_offset
          src[v.start_offset, v.length] = lit.b
        end
        File.binwrite(File.join(run_baked, rel(file)), src)
      end
    end

    def locked(name)
      dir = File.join(@work, ".lock")
      FileUtils.mkdir_p(dir)
      File.open(File.join(dir, name), File::RDWR | File::CREAT, 0o644) do |f|
        f.flock(File::LOCK_EX)
        yield
      end
    end

    def heredoc_end(node)
      ends = [0]
      walk(node) { |n| ends << n.closing_loc.end_offset if n.respond_to?(:heredoc?) && n.heredoc? }
      ends.max
    end

    def copy_tree(from, to, skip_top, inputs: true)
      work_rel = @work.start_with?("#{@root}/") ? rel(@work) : nil
      Dir.glob("**/*", File::FNM_DOTMATCH, base: from).sort.each do |r|
        next if r.end_with?("/.") || r == "."
        top = r.split("/").first
        next if skip_top.include?(top) || (work_rel && (r == work_rel || r.start_with?("#{work_rel}/")))
        src = File.join(from, r)
        next if File.directory?(src) || (!inputs && input?(r))
        FileUtils.mkdir_p(File.dirname(File.join(to, r)))
        FileUtils.cp(src, File.join(to, r))
      end
    end
  end

  # T4: a value as Ruby source, with the frozen? flags of stage 0.
  class Literal
    def initialize(frozen, name)
      @flags = frozen.each_char
      @name = name
      @seen = {}.compare_by_identity
    end

    def emit(v, ind = "", key: false)
      frozen = @flags.next == "1"
      case v
      when nil, true, false, Integer, Symbol then v.inspect
      when Float then float(v)
      when String
        # A String key of a Hash is always a frozen copy.
        return str(v) if key
        once(v) unless frozen
        frozen ? "#{str(v)}.freeze" : "+#{str(v)}"
      when Array
        once(v)
        lit = list(v.map { |e| emit(e, "#{ind}  ") }, ind, "[", "]")
        frozen ? "#{lit}.freeze" : lit
      when Hash
        once(v)
        if v.default || v.default_proc || v.compare_by_identity?
          raise Error.new("#{@name}: a Hash with a default or compare_by_identity has no literal", code: "SB0303")
        end
        pairs = v.map { |k, x| "#{emit(k, "#{ind}  ", key: true)} => #{emit(x, "#{ind}  ")}" }
        lit = list(pairs, ind, "{", "}")
        frozen ? "#{lit}.freeze" : lit
      when Range
        ends = [v.begin, v.end].map { |e| e.is_a?(Float) ? float(e) : e.inspect }
        "(#{ends[0]}#{v.exclude_end? ? '...' : '..'}#{ends[1]})"
      else
        raise Error.new("#{@name}: a #{v.class} has no Ruby literal", code: "SB0301")
      end
    rescue StopIteration
      raise Error.new("#{@name}: the frozen? flags of stage 0 do not match the value", code: "SB0304")
    end

    private

    def once(v)
      if @seen[v]
        raise Error.new("#{@name}: the value shares an object or has a cycle", code: "SB0302")
      end
      @seen[v] = true
    end

    def float(v)
      return v.positive? ? "Float::INFINITY" : "-Float::INFINITY" if v.infinite?
      return "Float::NAN" if v.nan?
      v.inspect
    end

    def str(v)
      return "#{v.inspect}.b" if v.encoding == Encoding::BINARY && !v.ascii_only?
      v.inspect
    end

    def list(items, ind, open, close)
      one = "#{open}#{items.join(', ')}#{close}"
      return one if items.size <= 8 && one.size <= 72 && !one.include?("\n")
      "#{open}\n#{items.map { |i| "#{ind}  #{i}" }.join(",\n")}\n#{ind}#{close}"
    end
  end
end
