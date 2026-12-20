module Kana
  def self.read(path)
    h = {}
    File.readlines(path, chomp: true).each do |line|
      k, v = line.split("\t")
      h[k] = v
    end
    h
  end

  # spinel: bake
  TABLE = read(File.join(__dir__, "../data/kana.tsv")).freeze
end
