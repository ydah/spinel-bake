# bake-baked: Shared::PAIR Shared::RING Shared::COUNTS Shared::STRS
require_relative "lib/shared"
p Shared::PAIR, Shared::PAIR[0].equal?(Shared::PAIR[1]), Shared::PAIR.frozen?, Shared::PAIR[0].frozen?
p Shared::RING[0], Shared::RING[1].equal?(Shared::RING)
p Shared::COUNTS["a"], Shared::COUNTS["b"]
p Shared::STRS, Shared::STRS[0].equal?(Shared::STRS[1]), Shared::STRS[0].equal?(Shared::STRS[2]), Shared::STRS[0].frozen?
