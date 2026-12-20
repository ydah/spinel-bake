# bake-baked: Values::STR Values::SYM Values::INT Values::BIG Values::FLOATS Values::INTS Values::WORDS Values::OPEN Values::HASH Values::NEST Values::RANGE Values::LIT Values::OPEN_RANGES Values::LINES Values::ODD Values::HIDDEN Values::USYM
require_relative "lib/values"

p Values::STR, Values::STR.frozen?
p Values::SYM
p Values::INT
p Values::BIG
p Values::FLOATS
p Values::INTS.sum
p Values::WORDS, Values::WORDS.frozen?, Values::WORDS[0].frozen?
Values::OPEN << "r"
Values::OPEN[0] << "?"
p Values::OPEN, Values::OPEN.frozen?
p Values::HASH, Values::HASH.frozen?
p Values::NEST["a"].sum + Values::NEST["b"].sum
p Values::RANGE, Values::RANGE.to_a.size
begin
  Values::INTS << 1
rescue FrozenError => e
  puts "FrozenError"
end
p Values::LIT.frozen?
p Values::OPEN_RANGES
p Values::LINES
p Values::ODD
p Values::USYM, Values::USYM.encoding
p Values.hidden
