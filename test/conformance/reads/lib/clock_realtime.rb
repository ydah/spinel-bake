module ClockRealtime
  # spinel: bake
  T = Process.clock_gettime(Process::CLOCK_REALTIME).to_i
end
