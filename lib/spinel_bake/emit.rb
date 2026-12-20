# frozen_string_literal: true

module SpinelBake
  # The Ruby source of a baked value (docs/spec.md, section 8). Three forms:
  #
  # - literal: the value as a Ruby literal, for a small value;
  # - packed: the bytes of a big Array of Integers, Floats or Strings, or
  #   of a Hash of Strings to Integers or Strings, in one String literal,
  #   unpacked at startup, in a shape that keeps the kind of the constant;
  # - marshal: Marshal.load of the bytes of stage 0, for a value that has
  #   no literal: an object of the program, a cycle, a Hash with a default.
  module Emit
    # A value at or above either size is big: auto writes it packed when
    # it can. ponytail: the numbers of bench/bake/packed.md, not a model of
    # the C compiler.
    LITERAL_MAX_ITEMS = 4096
    LITERAL_MAX_BYTES = 64 * 1024

    INT64 = (-(2**63)..(2**63 - 1))
    INT32 = (-(2**31)..(2**31 - 1))

    # The form chosen for a value: :literal, :packed or :marshal, its
    # source, and a word on its shape for the log.
    Plan = Struct.new(:form, :code, :shape, :kind)

    # The frozen? flags of stage 0, put on the objects of the value: the
    # walk is the one of Stage0::FROZEN_WALK, which goes into the Arrays
    # and the Hashes and visits each Array and Hash once.
    def self.flags(v, frozen, name)
      map = {}.compare_by_identity
      seen = {}.compare_by_identity
      i = 0
      walk = lambda do |x|
        if x.is_a?(Array) || x.is_a?(Hash)
          return if seen[x]
          seen[x] = true
        end
        map[x] = frozen[i] == "1"
        i += 1
        if x.is_a?(Array)
          x.each { |e| walk.(e) }
        elsif x.is_a?(Hash)
          x.each { |k, e| walk.(k); walk.(e) }
        end
      end
      walk.(v)
      return map if i == frozen.size
      raise Error.new("#{name}: the frozen? flags of stage 0 do not match the value", code: "SB0304")
    end

    def self.b64(bytes) = [bytes].pack("m0").inspect

    # Chooses the form of each value and writes its source.
    class Planner
      def initialize(mode:, wasm32: false)
        @mode = mode
        @wasm32 = wasm32
        @n = 0
      end

      # c: the constant; value: its Stage0::Value; ind: the indent of its line.
      # The locals of a form are named for its constant: two constants of
      # one module share its scope, and spinel types a local by all its
      # assignments.
      def plan(c, value, ind)
        plan = choose(c, value, ind)
        @n += 1
        return plan if plan.form == :literal
        plan.code = plan.code.gsub("__bake_", "__bake#{@n}_")
        plan
      end

      def literal(c, value, ind)
        obj = Marshal.load(value.bytes)
        @n += 1
        Plan.new(:literal, literal_of(obj, Emit.flags(obj, value.frozen, c.name), c.name, ind), shape(obj))
      end

      private

      def literal_of(obj, frozen, name, ind) = Literal.new(frozen, name, "__bake#{@n}_").emit(obj, ind)

      def choose(c, value, ind)
        obj = begin
          Marshal.load(value.bytes)
        rescue ArgumentError, TypeError => e
          e
        end
        return marshal(c, value, obj, ind) if @mode == "marshal" || obj.is_a?(Exception) && @mode == "auto"
        if obj.is_a?(Exception)
          raise Error.new("#{c.name}: the value has no literal (#{obj.message})", code: "SB0307")
        end
        frozen = Emit.flags(obj, value.frozen, c.name)
        check_wasm32(c, obj) if @wasm32
        packed = Packed.kind(obj, frozen, wasm32: @wasm32)
        case @mode
        when "packed"
          raise Error.new("#{c.name}: the value has no packed form (#{shape(obj)})", code: "SB0307") unless packed
          Plan.new(:packed, Packed.new(packed, frozen, @wasm32).emit(obj, ind), shape(obj), packed)
        when "literal"
          Plan.new(:literal, literal_of(obj, frozen, c.name, ind), shape(obj))
        else
          lit = begin
            literal_of(obj, frozen, c.name, ind)
          rescue Error
            nil
          end
          if lit && (!packed || (Emit.items(obj) < LITERAL_MAX_ITEMS && lit.bytesize < LITERAL_MAX_BYTES))
            Plan.new(:literal, lit, shape(obj))
          elsif packed
            Plan.new(:packed, Packed.new(packed, frozen, @wasm32).emit(obj, ind), shape(obj), packed)
          elsif lit
            Plan.new(:literal, lit, shape(obj))
          else
            marshal(c, value, obj, ind)
          end
        end
      end

      # ponytail: the walk does not go into the instance variables of an
      # object of the program, which come back as Marshal.load makes them.
      def marshal(_c, value, obj, ind)
        Plan.new(:marshal, MarshalForm.emit(value.bytes, value.frozen, ind),
                 obj.is_a?(Exception) ? "objects of the program" : shape(obj))
      end

      def check_wasm32(c, obj)
        bad = nil
        Emit.each_leaf(obj) { |x| bad ||= x if x.is_a?(Integer) && !INT32.cover?(x) }
        return unless bad
        raise Error.new("#{c.name}: #{bad} does not fit the 32-bit Integer of wasm32", code: "SB0306")
      end

      def count(n, word) = "#{n} #{word}#{n == 1 ? '' : 's'}"

      def shape(v)
        case v
        when Array
          kinds = v.map { |e| e.class }.uniq
          "Array of #{kinds.size == 1 ? kinds[0] : 'values'}, #{count(v.size, 'element')}"
        when Hash
          ks = v.keys.map(&:class).uniq
          vs = v.values.map(&:class).uniq
          "Hash of #{ks.size == 1 ? ks[0] : 'values'} to #{vs.size == 1 ? vs[0] : 'values'}, #{count(v.size, 'pair')}"
        else v.class.to_s
        end
      end
    end

    # The number of the objects of a value: its elements and pairs, deep.
    def self.items(v, seen = {}.compare_by_identity)
      return 1 unless v.is_a?(Array) || v.is_a?(Hash)
      return 0 if seen[v]
      seen[v] = true
      1 + (v.is_a?(Array) ? v.sum { |e| items(e, seen) } : v.sum { |k, e| items(k, seen) + items(e, seen) })
    end

    def self.each_leaf(v, seen = {}.compare_by_identity, &blk)
      if v.is_a?(Array) || v.is_a?(Hash)
        return if seen[v]
        seen[v] = true
        (v.is_a?(Array) ? v : v.flat_map { |k, e| [k, e] }).each { |e| each_leaf(e, seen, &blk) }
      else
        yield v
      end
    end

    # A value as a Ruby literal, with the frozen? flags of stage 0. An
    # object that the value holds twice is put in a local variable first,
    # so that it stays one object; a cycle has no literal.
    class Literal
      def initialize(frozen, name, prefix = "__bake_")
        @frozen = frozen
        @name = name
        @prefix = prefix
      end

      def emit(v, ind = "")
        @names = {}.compare_by_identity
        refs = {}.compare_by_identity
        count(v, refs, {}.compare_by_identity)
        shared = refs.select { |_, n| n > 1 }.keys
        return expr(v, ind) if shared.empty?
        # Each shared object after the shared objects it holds.
        order = []
        done = {}.compare_by_identity
        visit = lambda do |x|
          return unless x.is_a?(Array) || x.is_a?(Hash) || x.is_a?(String)
          return if done[x]
          done[x] = true
          (x.is_a?(Array) ? x : x.is_a?(Hash) ? x.flat_map { |k, e| [k, e] } : []).each { |e| visit.(e) }
          order << x if refs[x] > 1
        end
        visit.(v)
        lines = order.each_with_index.map do |x, i|
          code = expr(x, "#{ind}  ")
          @names[x] = "#{@prefix}#{i}"
          "#{@prefix}#{i} = #{code}"
        end
        "begin\n#{lines.map { |l| "#{ind}  #{l}\n" }.join}#{ind}  #{expr(v, "#{ind}  ")}\n#{ind}end"
      end

      private

      def count(v, refs, stack)
        return unless v.is_a?(Array) || v.is_a?(Hash) || v.is_a?(String)
        if stack[v]
          raise Error.new("#{@name}: the value has a cycle, which a literal cannot write", code: "SB0302")
        end
        refs[v] = (refs[v] || 0) + 1
        return if refs[v] > 1 || v.is_a?(String)
        stack[v] = true
        (v.is_a?(Array) ? v : v.flat_map { |k, e| [k, e] }).each { |e| count(e, refs, stack) }
        stack.delete(v)
      end

      def frozen?(v) = @frozen.fetch(v) { v.frozen? }

      def expr(v, ind, key: false)
        return @names[v] if @names.key?(v)
        case v
        when nil, true, false, Integer, Symbol then v.inspect
        when Float then Literal.float(v)
        when String
          # A String key of a Hash is always a frozen copy.
          return str(v) if key
          frozen?(v) ? "#{str(v)}.freeze" : "+#{str(v)}"
        when Array
          lit = list(v.map { |e| expr(e, "#{ind}  ") }, ind, "[", "]")
          freeze(v, lit)
        when Hash
          if v.default_proc || v.compare_by_identity?
            raise Error.new("#{@name}: a Hash with a default proc or compare_by_identity has no literal",
                            code: "SB0303")
          end
          pairs = v.map { |k, x| "#{expr(k, "#{ind}  ", key: true)} => #{expr(x, "#{ind}  ")}" }
          lit = list(pairs, ind, "{", "}")
          lit = "Hash.new(#{expr(v.default, ind)}).merge!(#{lit})" unless v.default.nil?
          freeze(v, lit)
        when Range
          ends = [v.begin, v.end].map { |e| e.is_a?(Float) ? Literal.float(e) : e.inspect }
          "(#{ends[0]}#{v.exclude_end? ? '...' : '..'}#{ends[1]})"
        else
          raise Error.new("#{@name}: a #{v.class} has no Ruby literal", code: "SB0301")
        end
      end

      # CRuby answers one shared object for each of `[].freeze` and
      # `{}.freeze`: an empty frozen Array or Hash is a copy, so that two of
      # them stay two objects.
      def freeze(v, lit)
        return lit unless frozen?(v)
        v.empty? && lit.size == 2 ? "#{lit}.dup.freeze" : "#{lit}.freeze"
      end

      def self.float(v)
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

    # A big value as the bytes of one String literal (base64), unpacked at
    # startup. `.to_s` and `.map { |x| x.to_i }` give the unpacked parts
    # the kinds of a literal: Spinel types String#unpack as untyped.
    class Packed
      KINDS = {
        ints: "Array of Integers", floats: "Array of Floats", strs: "Array of Strings",
        str_int: "Hash of Strings to Integers", str_str: "Hash of Strings to Strings"
      }.freeze

      # The kind of packed form of `v`, or nil.
      def self.kind(v, frozen, wasm32: false)
        range = wasm32 ? INT32 : INT64
        case v
        when Array
          return nil if v.empty?
          return :ints if v.all? { |e| e.is_a?(Integer) && range.cover?(e) }
          return :floats if v.all?(Float)
          return :strs if strings?(v, frozen)
        when Hash
          return nil if v.empty? || !v.default.nil? || v.default_proc || v.compare_by_identity?
          return nil unless strings?(v.keys, frozen, keys: true)
          return :str_int if v.each_value.all? { |e| e.is_a?(Integer) && range.cover?(e) }
          return :str_str if strings?(v.values, frozen)
        end
        nil
      end

      # Strings of one encoding (UTF-8 or binary), all frozen or all not,
      # none of them shared.
      def self.strings?(list, frozen, keys: false)
        return false unless list.all?(String)
        return false unless list.map(&:encoding).uniq.size == 1 && [Encoding::UTF_8, Encoding::BINARY].include?(list[0].encoding)
        return false unless keys || list.map { |s| frozen.fetch(s) { s.frozen? } }.uniq.size == 1
        list.map(&:object_id).uniq.size == list.size
      end

      def initialize(kind, frozen, wasm32)
        @kind = kind
        @frozen = frozen
        @int = wasm32 ? "l<*" : "q<*"
      end

      def emit(v, ind)
        fz = @frozen.fetch(v) { v.frozen? } ? ".freeze" : ""
        case @kind
        when :ints then "#{blob(v.pack(@int))}.unpack(#{@int.inspect}).map { |x| x.to_i }#{fz}"
        when :floats then "#{blob(v.pack('E*'))}.unpack(\"E*\").map { |x| x.to_f }#{fz}"
        when :strs
          body(ind, [
            *strings("s", v),
            "__bake_a = []",
            "__bake_i = 0",
            "__bake_at = 0",
            "while __bake_i < __bake_s_lens.size",
            "  __bake_a << __bake_s.byteslice(__bake_at, __bake_s_lens[__bake_i]).to_s#{elem_freeze(v)}",
            "  __bake_at += __bake_s_lens[__bake_i]",
            "  __bake_i += 1",
            "end",
            *last("__bake_a", fz)
          ])
        when :str_int, :str_str
          vals = if @kind == :str_int
                   ["__bake_v = #{blob(v.values.pack(@int))}.unpack(#{@int.inspect}).map { |x| x.to_i }"]
                 else
                   strings("v", v.values)
                 end
          val = if @kind == :str_int
                  "__bake_v[__bake_i]"
                else
                  "__bake_v.byteslice(__bake_vat, __bake_v_lens[__bake_i]).to_s#{elem_freeze(v.values)}"
                end
          body(ind, [
            *strings("k", v.keys),
            *vals,
            "__bake_h = {}",
            "__bake_i = 0",
            "__bake_at = 0",
            *(@kind == :str_str ? ["__bake_vat = 0"] : []),
            "while __bake_i < __bake_k_lens.size",
            "  __bake_h[__bake_k.byteslice(__bake_at, __bake_k_lens[__bake_i]).to_s] = #{val}",
            "  __bake_at += __bake_k_lens[__bake_i]",
            *(@kind == :str_str ? ["  __bake_vat += __bake_v_lens[__bake_i]"] : []),
            "  __bake_i += 1",
            "end",
            *last("__bake_h", fz)
          ])
        end
      end

      private

      def blob(bytes) = "#{Emit.b64(bytes)}.unpack1(\"m0\").to_s"

      def elem_freeze(list) = list.empty? || @frozen.fetch(list[0]) { list[0].frozen? } ? ".freeze" : ""

      # The Strings of `list` joined, and their byte sizes.
      def strings(tag, list)
        enc = list[0]&.encoding == Encoding::BINARY ? "" : ".force_encoding(Encoding::UTF_8)"
        ["__bake_#{tag} = #{blob(list.map(&:b).join)}#{enc}",
         "__bake_#{tag}_lens = #{blob(list.map(&:bytesize).pack('L<*'))}.unpack(\"L<*\").map { |x| x.to_i }"]
      end

      # The last lines of a form. The freeze is a statement of its own: a
      # big Hash built in a loop of a begin that ends in `h.freeze` comes
      # out wrong from spinel (5000 pairs of String to Integer).
      def last(var, fz) = fz.empty? ? [var] : ["#{var}.freeze", var]

      def body(ind, lines) = "begin\n#{lines.map { |l| "#{ind}  #{l}\n" }.join}#{ind}end"
    end

    # Marshal.load of the bytes of stage 0, and the frozen? flags put back
    # by the walk of stage 0: Spinel's Marshal.load takes no freeze:.
    module MarshalForm
      def self.emit(bytes, flags, ind)
        load = "Marshal.load(#{Emit.b64(bytes)}.unpack1(\"m0\").to_s)"
        return load unless flags.include?("1")
        lines = [
          "__bake_v = #{load}",
          "__bake_f = #{flags.inspect}",
          "__bake_s = [__bake_v]",
          "__bake_seen = {}",
          "__bake_i = 0",
          "while __bake_s.size > 0",
          "  __bake_o = __bake_s.pop",
          "  __bake_c = __bake_o.is_a?(Array) || __bake_o.is_a?(Hash)",
          "  if !__bake_c || !__bake_seen[__bake_o.object_id]",
          "    __bake_seen[__bake_o.object_id] = true if __bake_c",
          "    __bake_o.freeze if __bake_f.getbyte(__bake_i) == 49",
          "    __bake_i += 1",
          "    if __bake_o.is_a?(Array)",
          "      __bake_j = __bake_o.size - 1",
          "      while __bake_j >= 0",
          "        __bake_s << __bake_o[__bake_j]",
          "        __bake_j -= 1",
          "      end",
          "    elsif __bake_o.is_a?(Hash)",
          "      __bake_p = __bake_o.to_a",
          "      __bake_j = __bake_p.size - 1",
          "      while __bake_j >= 0",
          "        __bake_s << __bake_p[__bake_j][1]",
          "        __bake_s << __bake_p[__bake_j][0]",
          "        __bake_j -= 1",
          "      end",
          "    end",
          "  end",
          "end",
          "__bake_v"
        ]
        "begin\n#{lines.map { |l| "#{ind}  #{l}\n" }.join}#{ind}end"
      end
    end
  end
end
