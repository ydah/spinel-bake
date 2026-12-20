module UnusedEnv
  # used only at run time, never by stage 0
  def self.user = ENV.fetch("USER", "nobody")

  # spinel: bake
  TABLE = (1..10).map { |i| i * i }.freeze
end
