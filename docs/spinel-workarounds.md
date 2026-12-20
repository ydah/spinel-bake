# Workarounds of problems of Spinel

This file lists each place where spinel-bake, or the core branch
`build-time-init` of ydah/spinel, goes around a problem that Spinel itself
should fix. Add an entry when you add a workaround, and change its status
when Spinel fixes it. Only W10 has been sent upstream (as a fix PR).

The pin is fd01ed5fb (`SPINEL_COMMIT`, PR #15011). The reproducers of
W1, W2, W3 and W5 were run again on 2026-12-13 with a clean build of the
pin. Those of W6, W7 and W8 need the core branch, which is still on
08c8b1274: they were last run on 2026-12-12. The reproducers are in the
entries; run them from any directory.

`oracle_known.txt` (the list of values where Spinel and CRuby may differ,
README) has no entries: the oracle found no difference so far.

## W1 A big Hash literal takes minutes to compile

- Seen at: c37cf0644 (M0, `bench/bake/m0.md`); still at fd01ed5fb.
- Symptom: the C of a Hash literal is one function that builds every pair,
  and clang -O2 takes time quadratic in its size. A literal of 100000 words
  (2.4 MB) took 23.5 minutes (`cc_compile` 1410 s).
- Reproducer:

  ```sh
  for n in 5000 20000 40000; do
    ruby -e 'n = ARGV[0].to_i; puts "H = {"; n.times { |i| puts "  \"w#{i}\" => #{i}," }; puts "}.freeze"; puts "p H.size"' $n > lit$n.rb
    /usr/bin/time -p spinel lit$n.rb -o lit$n --timing 2>&1 | grep -E 'real|cc_compile'
  done
  ```

  At 9c5bbbc5e: 1.1 s, 5.8 s, 27.7 s (`cc_compile` 26.3 s at 40000). At
  08c8b1274: 1.3 s at 5000 and 13.3 s at 20000 (`cc_compile` 11.0 s; the
  machine had a load average of 56). At fd01ed5fb against 08c8b1274, one
  after the other with a load average of 57: 2.8 s against 8.7 s at 20000
  (`cc_compile` 2.1 s against 7.6 s, in 12 parts). Faster, but still one
  statement per element.
- What we do instead: the core does not write a baked value as a literal.
  It writes `static const` data (the Marshal bytes, a static Array, the
  keys and values of a Hash of Strings to Integers), which clang reads in
  seconds (`emit_baked_const`, `src/codegen_stmt.c` of the branch). M0
  writes a big Array of Integers, Floats or Strings, and a big Hash of
  Strings to Integers or Strings, packed: the bytes in one String literal,
  unpacked at startup (`Emit::Packed`, `bench/bake/m0.md`).
- What Spinel should change: build a big literal of constants from static
  data in a loop, as the core does for a baked Hash, instead of one
  statement per element (the Hash and Array literal emitters of
  `src/codegen_expr.c`).
- Status: open.

## W2 Marshal.load answers only general Arrays and Hashes

- Seen at: c37cf0644; still at fd01ed5fb.
- Symptom: whatever the bytes hold, `Marshal.load` answers a poly Array or
  Hash. A constant of a typed kind needs a copy after the load: a baked
  dictionary of 100000 words started in 60 ms against 20 ms for parsing
  its text (`bench/bake/m0.md`).
- Reproducer:

  ```sh
  printf 'X = Marshal.load(Marshal.dump([1, 2]))\nH = Marshal.load(Marshal.dump({"a" => 1}))\np X.sum, H["a"] + 1\n' > kind.rb
  spinel --emit-types kind.rb -o kind.json
  grep '"ConstantWriteNode"' kind.json   # X and H are "poly"
  ```

- What we do instead: the core writes a frozen Array of Integers, Floats or
  Strings as a static object (B4) and builds a Hash of Strings to Integers
  straight from its pairs (B7, `emit_baked_str_int_hash`). Any other value
  is loaded and copied with `sp_*_from_poly_array` and
  `sp_*_from_poly_hash` (`emit_baked_const`).
- What Spinel should change: a `Marshal.load` that builds the kind the
  receiving slot has (`sp_marshal_load` of `lib/sp_marshal.c`, given the
  target kind), so no copy follows.
- Status: open.

## W3 Marshal.dump refuses an object with a Hash instance variable

- Seen at: c37cf0644 (`docs/limitations.md`, the Marshal row); still at
  9c5bbbc5e. An Array of Integers in an instance variable dumps now.
  The reproducer prints `{"a" => 1}` at fd01ed5fb; the fixing commit was
  not looked for.
- Symptom: `no marshal_dump is defined for this object (TypeError)` where
  CRuby writes the object.
- Reproducer:

  ```sh
  cat > ivar.rb <<'EOF'
  class Box
    attr_reader :h
    def initialize = @h = {"a" => 1}
  end
  p Marshal.load(Marshal.dump(Box.new)).h
  EOF
  spinel ivar.rb -o ivar && ./ivar
  ```

- What we do instead: such a value does not bake. Stage 0 stops the build
  with the TypeError (docs/bake.md and the bake row of
  `docs/limitations.md` of the branch). The bake tests use objects whose
  instance variables are scalars or general Arrays (`test/bake/objects.rb`).
- What Spinel should change: dump and load typed-container instance
  variables in the per-class Marshal dispatcher (the Marshal codegen of
  `src/codegen.c`).
- Status: fixed upstream in `38b0260bef` (matz/spinel PR #14758, after
  the pin): the reproducer prints `{"a" => 1}` there. The bake keeps the
  workaround until the pin moves past it.

## W4 --emit-types writes no record for a constant assigned an object

- Seen at: c37cf0644 and 9c5bbbc5e.
- Symptom: `P1 = Pt.new(1)` has no `ConstantWriteNode` record, while
  `N1 = 1` has one. The reads of `P1` have their type.
- Reproducer:

  ```sh
  printf 'class Pt\n  def initialize(x) = @x = x\nend\nP1 = Pt.new(1)\nN1 = 1\np P1.class, N1\n' > emit.rb
  spinel --emit-types emit.rb -o emit.json
  grep '"ConstantWriteNode"' emit.json   # only N1 before 08c8b1274
  ```

- What we did instead: `make bake-test` checked the type of a baked object
  constant on its read (`tools/bake_check.sh` of the branch, the A7 check:
  `ConstantPathNode` `POINT`). It now checks the write, as for the others.
- What Spinel should change: give the write node of an object constant its
  settled type, so `build_types_json` (`src/codegen.c`) does not skip it.
- Status: fixed upstream in 08c8b1274 (PR #14755); workaround removed in
  baaa73765 of `build-time-init`.

## W5 An Integer that overflows raises by default where CRuby promotes

- Seen at: c37cf0644; still at fd01ed5fb. Documented behaviour of the
  default `--int-overflow` mode.
- Symptom: `(1..30).reduce(:*)` raises `integer overflow in * (RangeError)`.
  Stage 0 is compiled by Spinel with the build's mode, so a baked constant
  computed this way stops the build. A literal such as `3**50` folds to a
  Bignum at compile time and works.
- Reproducer:

  ```sh
  printf 'p (1..30).reduce(:*)\n' > ovf.rb
  spinel ovf.rb -o ovf && ./ovf                                   # RangeError
  spinel ovf.rb -o ovf --int-overflow=promote && ./ovf            # the Bignum
  ```

- What we do instead: the test of value kinds uses `BIG = 3**50`
  (`test/bake/lib/types.rb` of the branch) instead of a computed factorial.
- What Spinel should change: nothing, unless the default mode changes. A
  bake could compile stage 0 with `--int-overflow=promote`, but then stage 0
  would not compute what the program computes.
- Status: by design.

## W6 An object Array is narrowed only after the fixpoint

- Seen at: c37cf0644 (A7 on the branch); still at 08c8b1274.
- Symptom: the kind of an Array of one class of the program
  (`TY_OBJ_ARRAY`) is made only by the pass `narrow_object_arrays`, after
  the fixpoint, from the writes' right sides. Inference cannot be handed
  that kind during the fixpoint.
- Reproducer: `test/bake/types.rb` of the branch, constant `T::POINTS`:
  `--emit-types` shows `obj_array`, which comes from the narrowing of the
  right side, not from the baked value.
- What we do instead: a baked Array of objects takes `poly_array` from its
  value (`baked_kind`, `src/analyze_const.c` of the branch), and the
  narrowing pass decides the final kind; the load converts to it.
- What Spinel should change: let a slot be given an object Array kind
  during the fixpoint (`ty_array_of` and the narrowing in `src/analyze.c`).
- Status: open.

## W7 A static object's GC header cannot be read-only

- Seen at: c37cf0644 (B1-B2 on the branch, `docs/internals/bake.md`);
  still at 08c8b1274 (the mark still writes `h->marked`).
- Symptom: a major GC writes the header of every object it marks, also of
  an object that is old, pinned and frozen.
- Reproducer: `make bake-test` of the branch, then `nm -m` on a program
  with a static Array: `_so` (header and struct) is in `__DATA`, only `_sd`
  (the elements) is in `__TEXT,__const` (`docs/internals/bake.md`, The
  evidence).
- What we do instead: the header and struct of a static object
  (`SP_STATIC_GC_HDR`, `lib/sp_types.h` of the branch) are in `.data`, and
  only the elements are `const`.
- What Spinel should change: skip the mark write for a static object (a
  header bit the mark tests in `lib/sp_gc.c`), so the whole object can be in
  read-only memory and a board keeps it out of RAM.
- Status: open.

## W8 A value the compiler's Marshal reader cannot read keeps the inferred kind

- Seen at: c37cf0644 (A6 and A7 on the branch); still at 08c8b1274.
- Symptom: the reader of the core (`src/bake_marshal.c`) does not read a
  Hash with a default value or a Struct. For such a value, A7 cannot take
  the kind from the value.
- Reproducer: mark `X = Hash.new(0).merge("a" => 1)` with
  `# spinel: bake`; `--emit-types` shows the kind inferred from the right
  side, and the build prints `marshal`.
- What we do instead: the constant keeps the inferred kind and the value is
  loaded by `Marshal.load` at startup (docs/bake.md, Limits).
- What should change: the reader of the branch (not Spinel's runtime):
  read `}` (a Hash with a default) and `S` (a Struct) in
  `bake_marshal_read`.
- Status: open.

## W9 `tap` with a block that pushes the receiver into itself emits bad C

- Seen at: 08c8b1274.
- Symptom: the C does not compile: `passing 'sp_oint' to parameter of
  incompatible type 'sp_int'` (an Integer Array push, lib/sp_array.h).
  The same program without `tap` builds.
- Reproducer:

  ```sh
  printf 'a = [1].tap { |x| x << x }\np a.size, a[1].equal?(a)\n' > tap.rb
  spinel tap.rb -o tap        # C compilation failed; CRuby prints 2, true
  ```

- What we do instead: the bake test of a cyclic value builds it as
  `a = [1]; a << a` (`def cycle`, `test/bake/lib/types.rb` of the branch,
  ydah/spinel PR #3).
- What Spinel should change: the block parameter of `tap` keeps the
  receiver's Integer Array kind; a push of the receiver into itself should
  widen it to the general Array, as the form without `tap` does (the tap
  inlining in `src/analyze_infer.c`, the push in `src/codegen_call_array.c`).
- Status: fixed upstream in `281d6e8960` (matz/spinel PR #14831, after
  the pin): the reproducer prints `2` and `true` there. The test keeps
  `a = [1]; a << a` until the pin moves past it.

## W10 A constant given a method's `[str, hash]` is refused

- Seen at: 08c8b1274.
- Symptom: `a constant write given a Array, which no conversion keeps in its
  sp_StrArray * slot`. Inline (`def m = ["a", {}]`) or into a local, the
  same value builds.
- Reproducer:

  ```sh
  printf 'def m\n  h = {}\n  ["a", h]\nend\nC = m\np C\n' > r.rb
  spinel r.rb -o r            # refused; CRuby prints ["a", {}]
  ```

- What we do instead: nothing in the bake code; the bake fuzz (quality
  log) skips the cases it hits, since stage 0 is the same program.
- What Spinel should change: the constant slot is typed `sp_StrArray`
  without the empty Hash local; the join of the constant's kind
  (`infer_global_const_types`, `src/analyze_scope.c`) should see it.
- Status: open upstream (it still fails at `ad36eaca95`); fix proposed in
  ydah/spinel#19 and matz/spinel#15297, which run
  `infer_global_const_types` again after the backstop types the empty
  Hash local and the returns are computed again.

## W11 A Hash filled from an Array in a begin ending in `h.freeze` loses its values

- Seen at: fd01ed5fb.
- Symptom: in a module, a constant given a `begin` that fills a Hash from
  the elements of an Array and ends in `h.freeze` holds 0 for the values
  (or values of other pairs). The same code at the top level, or with
  `h` after the freeze, is right.
- Reproducer:

  ```sh
  printf 'module M\n  X = begin\n    vals = [5, 6]\n    h = {}\n    h["a"] = vals[0]\n    h["b"] = vals[1]\n    h.freeze\n  end\nend\np M::X\n' > r.rb
  spinel r.rb -o r && ./r     # {"a" => 0, "b" => 0}; CRuby prints {"a" => 5, "b" => 6}
  ```

- What we do instead: the packed form freezes in a statement of its own
  and ends in the local (`Packed#last`, `lib/spinel_bake/emit.rb`).
- What Spinel should change: the value of `h.freeze` as the last
  expression of the `begin` should be the Hash that the statements filled.
- Status: open; not sent upstream.

## W12 A constant given a method's empty local is defined nowhere

- Seen at: fd01ed5fb, by the fuzz (`test/fuzz/run.rb`).
- Symptom: `uninitialized constant X: defined nowhere in the program`, at
  compile time as a warning and at run time as a NameError, when the
  constant is given a method that answers a local holding `[]` or `{}`.
  A method that answers the literal itself is right. It is near W10: the
  kind of the empty local is not known when the constant is typed.
- Reproducer:

  ```sh
  printf 'def make\n  v = {}\n  v.freeze\nend\nX = make\np X\n' > r.rb
  spinel r.rb -o r && ./r     # NameError; CRuby prints {}
  ```

- What we do instead: nothing in the bake. Stage 0 fails on such a value
  (SB0212) as the program itself would; the fuzz skips a seed whose
  program spinel runs unlike CRuby before any bake.
- What Spinel should change: as W10, type the constant after the empty
  local has its kind.
- Status: open; not sent upstream.

## Fixed on fork branches

These are changes on `build-time-init` that are the fix in Spinel, not a
way around it.

- `sp_IntIntHash_from_poly_hash` and `sp_IntStrHash_from_poly_hash`
  (`lib/sp_poly_cold.c`): Spinel had no conversion from a general Hash to
  the Integer-keyed kinds, so a baked Hash of Integer keys crashed at load.
- A program with a baked constant sets `g_uses_marshal`
  (`src/codegen.c`): without it the Marshal tables were not installed and
  the load crashed.
- A baked constant's kind comes from its value (A7, `an_baked_value_type`):
  before it, `%w[x y z].each_with_index.to_h` was a general Hash, where its
  value is a Hash of Strings to Integers.
