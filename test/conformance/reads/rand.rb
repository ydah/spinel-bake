# The runtime of Linux seeds rand at startup, before the guard: the two
# runs stop it there.
require_relative "lib/rand"
p Rand::T
