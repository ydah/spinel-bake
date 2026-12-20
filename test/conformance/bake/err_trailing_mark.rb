# bake-impl-core: xfail the core takes a mark at the end of a line (spec: marks)
require_relative "lib/err_trailing_mark"
p ErrTrailingMark::A, ErrTrailingMark::B
