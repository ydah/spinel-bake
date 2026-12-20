module Quote
  # spinel: bake
  TEXT = File.read(File.join(__dir__, "../data/q\"x.txt")).chomp.freeze
end
