class Defs
  def x = 1
  alias_method :y, :x
  def self.w = 2
  private_class_method :w
  def self.z = w
  attr :v
  define_method(:m) { 3 }
  # spinel: bake
  T = [1, 2].sum
end
