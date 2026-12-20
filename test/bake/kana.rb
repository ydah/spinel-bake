# bake-baked: Kana::TABLE
require_relative "lib/kana"

p Kana::TABLE
p Kana::TABLE["ka"]
p Kana::TABLE.frozen?
p Kana::TABLE.size
