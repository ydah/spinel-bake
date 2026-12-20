# bake-impl-m0: xfail the guard of stage 0 (P2)
# bake-baked: UnusedEnv::TABLE
require_relative "lib/unused_env"
p UnusedEnv::TABLE.sum
