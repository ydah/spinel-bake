require_relative "lib/dict"

p Dict::WORDS.size
p Dict::WORDS[ARGV[0] || "w0"]
