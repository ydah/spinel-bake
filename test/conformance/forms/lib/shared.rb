module Shared
  def self.make
    a = [1, 2]
    [a, a]
  end

  def self.ring
    a = [1]
    a << a
    a
  end

  # spinel: bake
  PAIR = make.freeze

  # spinel: bake
  RING = ring

  # spinel: bake
  COUNTS = Hash.new(0).merge!("a" => 1)

  def self.strs
    s = +"x"
    [s, s, +"x"]
  end

  # spinel: bake
  STRS = strs
end
