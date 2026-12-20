# frozen_string_literal: true

module SpinelBake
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
