# frozen_string_literal: true

module SpinelBake
  # The values of stage 0 under spinel against CRuby's. A difference is a
  # bug of spinel; oracle_known.txt of the root (`Name<TAB>reason` lines)
  # lets a known one through.
  class Oracle
    def initialize(root, log)
      @root = root
      @log = log
    end

    def compare(consts, spinel_out, cruby_out)
      consts.each_index do |i|
        a, b = [spinel_out, cruby_out].map { |d| canonical(File.binread(File.join(d, "#{i}.marshal"))) }
        fa, fb = [spinel_out, cruby_out].map { |d| File.read(File.join(d, "#{i}.frozen")) }
        next if a == b && fa == fb
        what = a == b ? "frozen? flags #{fa} and #{fb}" : "values"
        msg = "oracle: #{consts[i].name}: spinel and CRuby give different #{what}"
        known = known_mismatch(consts[i].name)
        raise Error.new(msg, code: a == b ? "SB0503" : "SB0502") unless known
        @log.puts "spinel-bake: #{msg} (known: #{known})"
      end
    end

    private

    # The dump of CRuby of the value: the dumps compare where == does not
    # (NaN, 0.0 and -0.0). A value of a class of the program, which the
    # tool cannot load, compares by its bytes.
    def canonical(bytes)
      Marshal.dump(Marshal.load(bytes))
    rescue ArgumentError, TypeError
      bytes
    end

    def known_mismatch(name)
      path = File.join(@root, "oracle_known.txt")
      return nil unless File.file?(path)
      File.readlines(path, chomp: true).map { |l| l.split("\t", 2) }.find { |n, _| n == name }&.last
    end
  end
end
