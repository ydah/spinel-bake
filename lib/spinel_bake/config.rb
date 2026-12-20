# frozen_string_literal: true

module SpinelBake
  # The [bake] table of spin.toml, read strictly: a key, a type or a form
  # it does not know stops the build with its line and column. It reads the
  # part of TOML that [bake] uses: tables, strings, arrays of strings,
  # booleans and comments.
  module Config
    KEYS = { "inputs" => :strings, "allow" => :strings, "mode" => :string }.freeze
    MODES = %w[auto literal packed marshal].freeze
    DEFAULTS = { inputs: [], allow: [], mode: "auto", package: false }.freeze
    ALLOW = /\A(?:ENV:[A-Za-z_][A-Za-z0-9_]*|time|random)\z/

    class ParseError < Error; end

    def self.read(path)
      return DEFAULTS.dup unless File.file?(path)
      parse(File.read(path), File.basename(path))
    end

    def self.parse(text, name = "spin.toml")
      Parser.new(text, name).parse
    end

    class Parser
      def initialize(text, name)
        @s = text
        @name = name
        @i = 0
      end

      def parse
        cfg = DEFAULTS.dup
        seen = {}
        table = nil
        until eof?
          skip_ws_nl
          break if eof?
          if peek == "["
            table = header
            cfg[:package] = true if table == "package"
          elsif table == "bake"
            line = @i
            key = bare_key
            fail_at(line, "unknown key `#{key}` in [bake]; the keys are #{KEYS.keys.join(', ')}") unless KEYS[key]
            fail_at(line, "`#{key}` appears twice in [bake]") if seen[key]
            seen[key] = true
            skip_ws
            expect("=")
            skip_ws
            cfg[key.to_sym] = value(KEYS[key], key)
            end_of_line
          else
            # ponytail: skips the lines of another table one by one; a
            # multi-line string there that holds a line `[bake]` misleads it.
            skip_line
          end
        end
        check(cfg)
      end

      private

      def check(cfg)
        cfg[:allow].each do |a|
          next if a.match?(ALLOW)
          raise ParseError.new("[bake] allow: `#{a}` is not ENV:NAME, time or random", code: "SB0401", file: @name)
        end
        unless MODES.include?(cfg[:mode])
          raise ParseError.new("[bake] mode: `#{cfg[:mode]}` is not one of #{MODES.join(', ')}", code: "SB0401", file: @name)
        end
        cfg
      end

      def header
        start = @i
        if @s[@i, 2] == "[["
          skip_line
          return :other
        end
        @i += 1
        name = @s[@i...(@s.index("]", @i) || @s.size)]
        @i += name.size
        expect("]")
        end_of_line
        name = name.strip
        return name if %w[bake package].include?(name)
        fail_at(start, "the table [#{name}] is not read; [bake] has no subtables") if name.start_with?("bake.")
        :other
      end

      def bare_key
        start = @i
        @i += 1 while !eof? && peek.match?(/[A-Za-z0-9_-]/)
        fail_at(start, "a key of [bake] is a bare word") if start == @i
        @s[start...@i]
      end

      def value(type, key)
        start = @i
        case type
        when :string
          return string if %w[" '].include?(peek)
          fail_at(start, "`#{key}` is a string")
        when :strings
          fail_at(start, "`#{key}` is an array of strings, such as #{key} = [\"a\"]") unless peek == "["
          @i += 1
          list = []
          loop do
            skip_ws_nl
            break @i += 1 if peek == "]"
            fail_at(@i, "`#{key}` is an array of strings") unless %w[" '].include?(peek)
            list << string
            skip_ws_nl
            if peek == ","
              @i += 1
            elsif peek == "]"
              @i += 1
              break
            else
              fail_at(@i, "expected , or ] in the array `#{key}`")
            end
          end
          list
        end
      end

      ESC = { "b" => "\b", "t" => "\t", "n" => "\n", "f" => "\f", "r" => "\r", '"' => '"', "\\" => "\\" }.freeze

      def string
        start = @i
        q = peek
        fail_at(start, "multi-line strings are not read in [bake]") if @s[@i, 3] == q * 3
        @i += 1
        out = +""
        loop do
          fail_at(start, "the string does not end on its line") if eof? || peek == "\n"
          c = peek
          @i += 1
          break if c == q
          if c == "\\" && q == '"'
            e = peek
            @i += 1
            if ESC[e]
              out << ESC[e]
            elsif e == "u" || e == "U"
              n = e == "u" ? 4 : 8
              hex = @s[@i, n]
              fail_at(@i - 2, "a bad escape \\#{e}#{hex}") unless hex&.match?(/\A\h{#{n}}\z/)
              out << hex.to_i(16).chr(Encoding::UTF_8)
              @i += n
            else
              fail_at(@i - 2, "a bad escape \\#{e}")
            end
          else
            out << c
          end
        end
        out
      end

      def end_of_line
        skip_ws
        return skip_line if peek == "#"
        return if eof?
        return @i += 1 if peek == "\n"
        fail_at(@i, "unexpected `#{peek}`; one key = value on a line")
      end

      def expect(c)
        fail_at(@i, "expected `#{c}`") unless peek == c
        @i += 1
      end

      def skip_ws
        @i += 1 while !eof? && (peek == " " || peek == "\t" || peek == "\r")
      end

      # Blanks, newlines and comments.
      def skip_ws_nl
        loop do
          skip_ws
          if peek == "\n"
            @i += 1
          elsif peek == "#"
            skip_line
          else
            break
          end
        end
      end

      def skip_line
        nl = @s.index("\n", @i)
        @i = nl ? nl + 1 : @s.size
      end

      def peek = @s[@i]
      def eof? = @i >= @s.size

      def fail_at(pos, msg)
        line = @s[0...pos].count("\n") + 1
        col = pos - (@s.rindex("\n", pos - 1) || -1)
        col = 1 if pos.zero?
        raise ParseError.new(msg, code: "SB0401", file: @name, line: line, column: col)
      end
    end
  end
end
