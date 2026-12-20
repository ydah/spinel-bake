require "socket"
module SocketRead
  # spinel: bake
  T = (TCPSocket.new("127.0.0.1", 9) rescue 0).to_s.freeze
end
