class Pt
  attr_reader :x
  def initialize(x)
    @x = x
  end
end

module ErrObject
  # spinel: bake
  ORIGIN = Pt.new(0)
end
