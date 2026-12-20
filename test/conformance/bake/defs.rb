# bake-impl-core: xfail the core refuses attr, alias_method, define_method and the *_class_method calls (spec: definitions)
# bake-baked: Defs::T
require_relative "lib/defs"
p Defs.new.y, Defs.z, Defs.new.m, Defs::T
