# frozen_string_literal: true

require "json"

module SpinelBake
  # An error of spinel-bake. With a code, its message is the line of the
  # diagnostic (`FILE:LINE: error[SB0101]: TEXT`) and a line of hint.
  class Error < StandardError
    attr_reader :code, :file, :line, :column, :text, :hint

    def initialize(text = nil, code: nil, file: nil, line: nil, column: nil, hint: nil)
      @text = text
      @code = code
      @file = file
      @line = line
      @column = column
      @hint = hint || (code && Diagnostic::CODES.dig(code, :hint))
      super(code ? Diagnostic.format("error", code, [file, line, column], text, @hint) : text)
    end

    def to_h = Diagnostic.to_h("error", code, file, line, text, hint, column)
  end

  # The codes of the diagnostics (docs/spec.md, section 7). The hundreds name
  # the kind: SB01 marks and definitions, SB02 the reads of stage 0, SB03
  # values and their writing, SB04 the cache, the toolchain and the
  # configuration, SB05 --check and the oracle.
  module Diagnostic
    CODES = {
      "SB0101" => { title: "no constant has the mark",
                    hint: "put `# spinel: bake` on the line before a constant assignment",
                    text: "The entry file and the files it loads with require_relative have no `# spinel: bake` " \
                          "mark.\n\n    # spinel: bake\n    TABLE = build_table.freeze" },
      "SB0102" => { title: "the mark is at the end of a line",
                    hint: "put `# spinel: bake` on a line of its own, right before the assignment",
                    text: "A mark at the end of a line (`A = 1 # spinel: bake`) is an error: it would be read as " \
                          "the mark of the constant on the next line." },
      "SB0103" => { title: "the mark is not right before a constant assignment",
                    hint: "put the mark on the line right before `NAME = value`",
                    text: "The line after a mark must start a constant assignment outside methods, blocks and " \
                          "singleton classes, with a name known before it runs (not `self::X`)." },
      "SB0104" => { title: "the file of a baked constant holds a statement that is not a definition",
                    hint: "move the baked constant to a file of definitions only",
                    text: "Stage 0 loads the file of each baked constant, so the file may hold definitions only: " \
                          "class, module, def, constant assignments, require, require_relative, attr*, include, " \
                          "extend, prepend, the visibility calls, alias_method, define_method, " \
                          "private_constant and public_constant." },
      "SB0105" => { title: "the file of a baked constant is outside the root",
                    hint: "put spin.toml in a directory above both",
                    text: "The root is the nearest directory above the entry with spin.toml. Each file of a " \
                          "baked constant must be under it, so that the baked tree holds it." },
      "SB0106" => { title: "a `# spinel:` comment of an unknown form",
                    hint: "write the mark as `# spinel: bake`, alone on its line",
                    text: "A comment that starts with `# spinel:` and is not the mark is an error, so that a form " \
                          "of a later version is not read as a comment." },
      "SB0107" => { title: "a syntax error",
                    hint: "fix the syntax; CRuby reports the same",
                    text: "Prism could not parse a file that stage 0 loads." },
      "SB0201" => { title: "stage 0 read a file that is not an input",
                    hint: "add it to [bake] inputs of spin.toml, or compute it at run time",
                    text: "Stage 0 may open the Ruby files it loads and the files of [bake] inputs. Another " \
                          "file, or a directory listing or the attributes of one, is not in the key of the cache: " \
                          "a change of it would not bake again." },
      "SB0202" => { title: "stage 0 reads the environment",
                    hint: "add ENV:NAME to [bake] allow of spin.toml, or read it at run time",
                    text: "An environment variable of the build machine is not the one of the machine that runs " \
                          "the program. Stage 0 starts with the variables of [bake] allow only." },
      "SB0203" => { title: "stage 0 reads the time",
                    hint: "add \"time\" to [bake] allow of spin.toml, or read it at run time",
                    text: "The time of the build is baked as a constant. Allow it only when that is the meaning." },
      "SB0204" => { title: "stage 0 reads random numbers",
                    hint: "add \"random\" to [bake] allow of spin.toml, or use a fixed seed",
                    text: "A random value would be the same in each run of the program." },
      "SB0205" => { title: "stage 0 reads the working or home directory",
                    hint: "build the path from __dir__ at run time, or do not bake it",
                    text: "Dir.pwd, Dir.home and getcwd name the build machine." },
      "SB0206" => { title: "stage 0 reads ARGV or $0",
                    hint: "read the arguments at run time",
                    text: "The arguments of stage 0 have nothing to do with the ones of the program, so a baked " \
                          "constant may not read them." },
      "SB0207" => { title: "stage 0 reads the name of the host",
                    hint: "read it at run time, or do not bake it",
                    text: "gethostname and uname name the build machine." },
      "SB0208" => { title: "stage 0 runs a command",
                    hint: "run it at run time, or put its output in a file of [bake] inputs",
                    text: "A command of the build machine (system, a backquote, popen, spawn, fork, exec) is not " \
                          "in the key of the cache." },
      "SB0209" => { title: "stage 0 opens a socket",
                    hint: "fetch the data before the build and list the file in [bake] inputs",
                    text: "The network is not an input." },
      "SB0210" => { title: "two runs of stage 0 gave two values",
                    hint: "find what the value depends on and make it an input, or allow it",
                    text: "Stage 0 runs twice on a miss of the cache and compares the Marshal bytes and the " \
                          "frozen? flags of each value. A constant that reads an allowed time or random number " \
                          "is left out of the comparison." },
      "SB0211" => { title: "the value holds a path of the build machine",
                    hint: "compute the path at run time, or do not bake it",
                    text: "The bytes of the value hold the root of the project or the directory stage 0 ran in, " \
                          "such as a path built from __dir__." },
      "SB0212" => { title: "stage 0 raised",
                    hint: "run the marked file under CRuby to see the error",
                    text: "Stage 0 stopped with an exception or a non-zero status." },
      "SB0213" => { title: "the static check sees a read of the build machine",
                    hint: "the guard of stage 0 stops the read if it runs; move it out of the file to quiet this",
                    text: "A warning: a file of stage 0 names ENV, Time.now, rand, Random, Dir.pwd or Dir.home. " \
                          "The guard stops the read only when stage 0 runs it." },
      "SB0214" => { title: "[bake] allow names a variable that looks like a secret",
                    hint: "read a secret at run time; a baked value is in the binary for anyone to read",
                    text: "A warning: the name of an allowed variable has TOKEN, SECRET, PASSWORD or KEY in it. " \
                          "The value of the build machine is written into the program." },
      "SB0301" => { title: "the value has no form to bake",
                    hint: "bake a value of nil, true, false, Integer, Float, String, Symbol, Array, Hash, Range " \
                          "or an object of the program",
                    text: "The value holds an object that Marshal cannot write, such as a Proc or an IO." },
      "SB0302" => { title: "the value has a cycle",
                    hint: "use mode = \"auto\" or \"marshal\" in [bake] of spin.toml",
                    text: "A literal cannot write an object that holds itself. The marshal form keeps the cycle." },
      "SB0303" => { title: "a Hash with a default proc or compare_by_identity",
                    hint: "use mode = \"auto\" or \"marshal\" in [bake] of spin.toml",
                    text: "A Hash literal has no default proc and compares by eql?. The marshal form keeps " \
                          "compare_by_identity; Marshal cannot write a Proc." },
      "SB0304" => { title: "the frozen? flags of stage 0 do not match the value",
                    hint: "report it with the value; it is a bug of spinel-bake or of spinel",
                    text: "Stage 0 writes the frozen? flag of each object of the value in the order of a walk. " \
                          "The flags did not fit the value read back." },
      "SB0305" => { title: "the baked constant changed its kind",
                    hint: "write the constant as a literal (mode = \"literal\"), or leave it to the compiler",
                    text: "spinel --emit-types gave the constant of the baked tree another kind than the one " \
                          "of a literal of the same value; the code that reads it would box it." },
      "SB0306" => { title: "an Integer does not fit 32 bits for wasm32",
                    hint: "keep the values in 32 bits, or build for another target",
                    text: "Integer is 32-bit on wasm32-wasi and wasm32-emscripten." },
      "SB0307" => { title: "the value has no literal",
                    hint: "use mode = \"auto\" or \"marshal\" in [bake] of spin.toml",
                    text: "mode = \"literal\" or \"packed\" was asked for a value that the form cannot write, " \
                          "such as an object of the program." },
      "SB0401" => { title: "spin.toml cannot be read",
                    hint: "write [bake] as docs/spec.md shows",
                    text: "[bake] takes inputs (an array of strings), allow (an array of strings) and mode (a " \
                          "string). Another key, type or form stops the build." },
      "SB0402" => { title: "spinel failed",
                    hint: "run the same spinel command by hand to see the whole error",
                    text: "spinel did not compile stage 0, the original or the baked tree." },
      "SB0403" => { title: "a program of the toolchain is missing",
                    hint: "pass --spinel, set SPINEL, or run spinel-bake doctor",
                    text: "spinel, spin, the CRuby of the oracle or the C compiler was not found." },
      "SB0404" => { title: "no such entry file",
                    hint: "pass the path of the program's main file",
                    text: "The entry file does not exist." },
      "SB0405" => { title: "spin flags failed",
                    hint: "run spin flags in the root to see the error",
                    text: "spin.toml has [package], so the flags of the build come from spin flags." },
      "SB0406" => { title: "the guard did not build",
                    hint: "run spinel-bake doctor",
                    text: "The C of the guard of stage 0 did not compile with the C compiler of spinel." },
      "SB0501" => { title: "--check: two runs give two outputs",
                    hint: "compare the baked tree in build/bake/baked with the value of CRuby",
                    text: "The original and the baked tree, under spinel and CRuby, must give the same output." },
      "SB0502" => { title: "the oracle: spinel and CRuby give different values",
                    hint: "report it to spinel; add `NAME<TAB>reason` to oracle_known.txt to go on",
                    text: "Stage 0 runs under CRuby too, and the Marshal bytes of each value must be the same." },
      "SB0503" => { title: "the oracle: spinel and CRuby give different frozen? flags",
                    hint: "report it to spinel; add `NAME<TAB>reason` to oracle_known.txt to go on",
                    text: "As SB0502, for the frozen? flags." },
      "SB0504" => { title: "stage 0 failed under CRuby",
                    hint: "run the marked file under CRuby to see the error",
                    text: "The oracle could not run stage 0." }
    }.freeze

    def self.format(severity, code, where, text, hint)
      loc = where.compact.join(":")
      head = [loc.empty? ? nil : loc, "#{severity}[#{code}]", text].compact.join(": ")
      hint ? "#{head}\n  hint: #{hint}" : head
    end

    def self.to_h(severity, code, file, line, text, hint, column = nil)
      { "severity" => severity, "code" => code, "file" => file, "line" => line, "column" => column,
        "message" => text, "hint" => hint }.compact
    end

    # The text of `spinel-bake explain CODE`.
    def self.explain(code)
      c = CODES[code] or return nil
      "#{code}: #{c[:title]}\n\n#{c[:text]}\n\nhint: #{c[:hint]}\n"
    end

    # Writes the warnings and the notes of a bake, as text or JSON lines.
    class Reporter
      attr_reader :json

      def initialize(io, json: false)
        @io = io
        @json = json
      end

      def warn(code, text, file: nil, line: nil, hint: nil)
        hint ||= CODES.dig(code, :hint)
        if @json
          @io.puts JSON.generate(Diagnostic.to_h("warning", code, file, line, text, hint))
        else
          @io.puts "spinel-bake: #{Diagnostic.format('warning', code, [file, line], text, hint)}"
        end
      end

      def error(e)
        if @json
          @io.puts JSON.generate(e.respond_to?(:to_h) ? e.to_h : Diagnostic.to_h("error", nil, nil, nil, e.message, nil))
        else
          @io.puts "spinel-bake: #{e.message}"
        end
      end

      # A note: a line of progress, such as a hit of the cache.
      def puts(line)
        @io.puts(@json ? JSON.generate({ "severity" => "note", "message" => line.delete_prefix("spinel-bake: ") }) : line)
      end
    end
  end
end
