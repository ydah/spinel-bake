require_relative "lib/table"

p Table::INTS.size, Table::INTS.sum
p Table::FLOATS[1], Table::FLOATS.sum.round(6)
