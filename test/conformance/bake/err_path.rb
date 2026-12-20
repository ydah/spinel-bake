# bake-impl-core: xfail the core does not look for the path in the value (spec: values)
require_relative "lib/err_path"
p ErrPath::DIR.size > 0
