# bake-env: SPINEL_BAKE_GREETING=hello
# bake-baked: Greeting::TEXT
require_relative "lib/greeting"
puts Greeting::TEXT
