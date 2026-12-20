module Big
  # spinel: bake
  INTS = (0...5000).map { |i| i * i - 70_000 }.freeze

  # spinel: bake
  FLOATS = (0...5000).map { |i| i / 8.0 }.freeze

  # spinel: bake
  WORDS = (0...5000).map { |i| "w#{i}é" }.freeze

  # spinel: bake
  INDEX = (0...5000).to_h { |i| ["k#{i}", i * 3] }.freeze

  # spinel: bake
  NAMES = (0...3000).to_h { |i| ["k#{i}", "v#{i}"] }
end
