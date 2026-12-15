module Names
  ALL = File.readlines(File.join(__dir__, "../data/names.txt"), chomp: true).freeze
end
