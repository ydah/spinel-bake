module Two
  # spinel: bake
  ALL = %w[a b].map { |n| File.read(File.join(__dir__, "../data/#{n}.txt")).chomp }.freeze
end
