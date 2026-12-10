module Table
  PATH = File.join(__dir__, "../data/table.txt")

  def self.ints(path)
    File.readlines(path).map { |l| l.split(" ")[0].to_i }
  end

  def self.floats(path)
    File.readlines(path).map { |l| l.split(" ")[1].to_f }
  end

  # spinel: bake
  INTS = ints(PATH).freeze
  # spinel: bake
  FLOATS = floats(PATH).freeze
end
