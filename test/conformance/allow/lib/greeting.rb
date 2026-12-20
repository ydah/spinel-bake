module Greeting
  # spinel: bake
  TEXT = ENV.fetch("SPINEL_BAKE_GREETING", "none").freeze
end
