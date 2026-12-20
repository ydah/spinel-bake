# bake-baked: Big::INTS Big::FLOATS Big::WORDS Big::INDEX Big::NAMES
require_relative "lib/big"
p Big::INTS.size, Big::INTS.sum, Big::INTS[4999], Big::INTS.frozen?
p Big::FLOATS.sum, Big::FLOATS[3]
p Big::WORDS.size, Big::WORDS[4321], Big::WORDS[4321].frozen?, Big::WORDS.sum { |w| w.size }
p Big::INDEX.size, Big::INDEX["k4999"], Big::INDEX.frozen?
p Big::NAMES.size, Big::NAMES["k2999"], Big::NAMES.frozen?, Big::NAMES.keys[1].frozen?
