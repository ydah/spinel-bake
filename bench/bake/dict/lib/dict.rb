module Dict
  def self.read(path)
    h = {}
    File.readlines(path, chomp: true).each { |w| h[w] = h.size }
    h
  end

  # spinel: bake
  WORDS = read(File.join(__dir__, "../data/words.txt")).freeze
end
