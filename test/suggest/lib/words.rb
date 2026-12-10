module Words
  def self.build(n)
    h = {}
    n.times { |i| h["w#{i * 7919 % n}"] = i }
    h
  end

  LIMIT = 30000
  INDEX = build(LIMIT)
end
