module Values
  # spinel: bake
  STR = ("ab" * 3).freeze
  # spinel: bake
  SYM = "sym".to_sym
  # spinel: bake
  INT = (1..100).sum
  # spinel: bake
  BIG = 2**70
  # spinel: bake
  FLOATS = [0.1, 1.0 / 3, 1e20, -0.0, 2.5e-8].freeze
  # spinel: bake
  INTS = (1..20).map { |i| i * i }.freeze
  # spinel: bake
  WORDS = %w[x y z].map { |w| w * 2 }.freeze
  # spinel: bake
  OPEN = %w[p q].map { |w| w + "!" }
  # spinel: bake
  HASH = { "one" => 1, "two" => 2, "three" => 3 }.freeze
  # spinel: bake
  NEST = { "a" => [1, 2], "b" => [3] }.freeze
  # spinel: bake
  RANGE = (1..10)
  # spinel: bake
  LIT = "lit"
  # spinel: bake
  OPEN_RANGES = [Range.new(nil, nil), Range.new(nil, 3, true), Range.new(2, nil)].freeze
  # spinel: bake
  LINES = <<~T.split.map(&:upcase).freeze
    alpha beta
    gamma
  T
  # spinel: bake
  ODD = [0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0].freeze
  # spinel: bake
  HIDDEN = [7, 8].map { |x| x * 2 }.freeze
  private_constant :HIDDEN
  def self.hidden = HIDDEN
  # spinel: bake
  USYM = "\u3042".to_sym
end
