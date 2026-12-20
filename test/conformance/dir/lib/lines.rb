module Lines
  # spinel: bake
  ALL = File.readlines(File.join(__dir__, "../data/lines.txt"), chomp: true).freeze
end
