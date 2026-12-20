require "socket"
module Gethostname
  # spinel: bake
  T = Socket.gethostname.freeze
end
