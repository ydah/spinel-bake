# frozen_string_literal: true

require "optparse"
require "shellwords"
require "time"

module SpinelBake
  # The command line: spinel-bake [COMMAND] [options] ...
  module CLI
    USAGE = <<~TEXT
      Usage: spinel-bake [bake] [options] ENTRY.rb [-- ARGS]
             spinel-bake check [options] ENTRY.rb [-- ARGS]
             spinel-bake suggest [--apply] [options] ENTRY.rb [-- ARGS]
             spinel-bake cache status|explain|prune [options] [ENTRY.rb]
             spinel-bake explain CODE
             spinel-bake doctor [options] [ENTRY.rb]

      bake     compute the marked constants and write the baked tree
      check    bake, then compile and run both trees, and compare (T5)
      suggest  time the constants of one run and list the candidates (T9);
               --apply marks them, bakes and checks
      cache    status: the entries; explain: whether ENTRY bakes from the
               cache, or what changed; prune: remove the old entries
      explain  the text of an error code (SB0201)
      doctor   check the toolchain
    TEXT
    COMMANDS = %w[bake check suggest cache explain doctor].freeze

    def self.run(argv, out: $stdout, err: $stderr)
      cmd = nil
      opts = {}
      json = false
      apply = false
      parser = OptionParser.new do |o|
        o.banner = USAGE
        o.separator ""
        o.on("-o DIR", "work directory; the baked tree goes to DIR/baked (default ROOT/build/bake)") { |v| opts[:work] = v }
        o.on("--spinel CMD", "the spinel command (default $SPINEL, then spinel)") { |v| opts[:spinel] = v }
        o.on("--ruby CMD", "the CRuby of the oracle (default the ruby that runs this)") { |v| opts[:ruby] = v }
        o.on("--int-overflow MODE", "pass --int-overflow=MODE to spinel") { |v| opts[:int_overflow] = v }
        o.on("--spinel-flags FLAGS", "more flags of spinel, split as a shell does") do |v|
          opts[:spinel_flags] = Shellwords.split(v)
        end
        o.on("--mode MODE", "auto, literal, packed or marshal (default: mode of [bake], then auto)") { |v| opts[:mode] = v }
        o.on("--format FORMAT", %w[text json], "text or json: the diagnostics as JSON lines") { |v| json = v == "json" }
        o.on("--check", "the same as the command check") { cmd = "check" }
        o.on("--suggest", "the same as the command suggest") { cmd = "suggest" }
        o.on("--apply", "suggest: mark the candidates, bake and check") { apply = true }
      end
      pr = nil
      ok = false
      begin
        args = parser.parse(argv)
        log = Diagnostic::Reporter.new(err, json: json)
        cmd ||= COMMANDS.include?(args.first) ? args.shift : "bake"
        case cmd
        when "explain"
          code = args.first or raise OptionParser::MissingArgument, "CODE"
          text = Diagnostic.explain(code.upcase) or raise Error.new("no such code: #{code}")
          out.print(json ? JSON.generate({ "code" => code.upcase, **Diagnostic::CODES[code.upcase] }) + "\n" : text)
          ok = true
          return 0
        when "doctor"
          ok = doctor(args.first, opts, out, json)
          return ok ? 0 : 1
        when "cache"
          sub = args.shift
          unless %w[status explain prune].include?(sub)
            raise OptionParser::InvalidArgument, "cache #{sub}: use status, explain or prune"
          end
          if sub != "explain"
            cache(sub, args.first, opts, out, json)
            ok = true
            return 0
          end
        end
        unless (entry = args.shift)
          err.print(parser.help)
          return 2
        end
        args.shift if args.first == "--"
        pr = Project.new(entry, **opts, log: log)
        case cmd
        when "cache"
          key, hit, changed = pr.cache_status
          why = hit ? "cached (#{key[0, 12]})" : "not cached (#{changed ? "changed: #{changed.join(', ')}" : 'no earlier bake'})"
          out.puts(json ? JSON.generate({ "key" => key, "hit" => hit, "changed" => changed }) : "stage 0: #{why}")
        when "suggest"
          rows = pr.suggest(args)
          out.print(json ? pr.suggest_json(rows) : pr.suggest_text(rows))
          if apply
            marked = pr.apply(rows, args)
            log.puts "spinel-bake: marked #{marked.empty? ? 'nothing' : marked.map(&:name).join(', ')}"
          end
        else
          consts = pr.bake
          log.puts "spinel-bake: baked #{consts.map(&:name).join(', ')} into #{File.join(pr.work, 'baked')}"
          out.print pr.check(args) if cmd == "check"
        end
        ok = true
        0
      rescue Error, OptionParser::ParseError, SystemCallError => e
        Diagnostic::Reporter.new(err, json: json).error(e)
        1
      ensure
        pr&.close(ok: ok)
      end
    end

    def self.work_of(entry, opts)
      return File.expand_path(opts[:work]) if opts[:work]
      dir = entry ? File.dirname(File.expand_path(entry)) : Dir.pwd
      File.join(SpinelBake.find_root(dir), "build/bake")
    end

    def self.cache(sub, entry, opts, out, json)
      c = Cache.new(work_of(entry, opts))
      if sub == "prune"
        gone = c.prune
        out.puts(json ? JSON.generate({ "removed" => gone }) : (gone.empty? ? "nothing to remove" : gone.map { |g| "removed #{g}" }))
        return
      end
      list = c.entries
      if json
        list.each do |key, m, bytes, mtime|
          out.puts JSON.generate({ "key" => key, "entry" => m["entry"], "consts" => m["consts"].map { |x| x["name"] },
                                   "bytes" => bytes, "time" => mtime.utc.iso8601 })
        end
      else
        out.puts "no entries" if list.empty?
        list.each do |key, m, bytes, mtime|
          out.puts format("%s  %-20s  %8d bytes  %s  %s", key[0, 12], m["entry"], bytes,
                          mtime.strftime("%Y-%m-%d %H:%M"), m["consts"].map { |x| x["name"] }.join(", "))
        end
      end
    end

    # Checks the programs a bake runs. Returns whether all are there.
    def self.doctor(entry, opts, out, json)
      tc = Toolchain.new(spinel: opts[:spinel] || ENV["SPINEL"] || "spinel", ruby: opts[:ruby] || RbConfig.ruby,
                         flags: opts[:spinel_flags] || [])
      root = SpinelBake.find_root(entry ? File.dirname(File.expand_path(entry)) : Dir.pwd)
      checks = {
        "ruby" => -> { "#{RUBY_DESCRIPTION}#{RUBY_VERSION >= '4.0' ? '' : ' (4.0 or later is needed)'}" },
        "prism" => -> { Prism::VERSION },
        "spinel" => -> { "#{tc.spinel_path} (#{tc.version})" },
        "spinel runtime" => lambda do
          Dir.mktmpdir do |d|
            f = File.join(d, "a.rb")
            File.write(f, "p 1\n")
            "#{tc.deps(f).size} files"
          end
        end,
        "C compiler and guard" => lambda do
          Dir.mktmpdir { |d| "#{tc.cc}, #{File.basename(Guard.object(d, tc.cc))}" }
        end,
        "oracle" => -> { tc.oracle },
        "spin.toml" => lambda do
          path = File.join(root, "spin.toml")
          next "none in #{root}" unless File.file?(path)
          cfg = Config.read(path)
          tc.use_spin(root) if cfg[:package]
          "#{path}: inputs #{cfg[:inputs].inspect}, allow #{cfg[:allow].inspect}, mode #{cfg[:mode]}" \
            "#{cfg[:package] ? ", spin flags #{tc.flags.join(' ')}" : ''}"
        end
      }
      ok = true
      checks.each do |name, fn|
        begin
          detail = fn.call
          good = !detail.include?("is needed")
        rescue Error => e
          detail = e.message.lines.first.chomp
          good = false
        end
        ok &&= good
        out.puts(json ? JSON.generate({ "check" => name, "ok" => good, "detail" => detail }) : "#{good ? 'ok  ' : 'FAIL'} #{name}: #{detail}")
      end
      ok
    end
  end
end
