module ErrRaise
  def self.load
    raise ArgumentError, "bad table"
  end

  # spinel: bake
  T = load
end
