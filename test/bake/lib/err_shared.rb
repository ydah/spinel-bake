module ErrShared
  def self.make
    a = [1, 2]
    [a, a]
  end

  # spinel: bake
  PAIR = make.freeze
end
