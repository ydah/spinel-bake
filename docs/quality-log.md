# Quality log of build-time init

Each hypothesis about the build-time init, how it was checked, and the
result. It covers spinel-bake and the core branch `build-time-init` of
ydah/spinel. The checks ran on macOS (arm64) on 2026-12-13, with the
core branch on Spinel 08c8b1274.

The bake fuzz used below is a generator of random baked values (Arrays,
Hashes, Strings, Floats, Bignums, Ranges, Symbols and objects of a small
class), with parts shared, frozen or in a cycle. Each case is baked, its
output is compared with CRuby's, and it runs a second time under
`SPINEL_GC_VERIFY=1 SPINEL_GC_STRESS=2`. The fuzz printed each value with
its identity (which parts are the same object) and its frozen flags. 126
seeds ran.

## Fixed

| # | Hypothesis | How it was checked | Result |
|---|---|---|---|
| 1 | A cyclic baked value (`a = [1]; a << a`) breaks the kind inference of A7. | `test/bake/types.rb` with such a constant. | True: `baked_kind` walked the cycle and the compiler crashed (SIGSEGV). Fixed in ydah/spinel#3. |
| 2 | A static baked Array of Strings keeps the identity of its Strings. | `["x".dup.freeze, "x".dup.freeze].freeze`, `equal?` against CRuby. | False: each element was the literal of its text, the same object as an equal String of the value, of another constant, or a literal. Fixed in ydah/spinel#6: each baked String is a static String of its own. |
| 3 | The marshal way is safe when the GC runs during the load. | Bake fuzz, then a reduced case under `SPINEL_GC_VERIFY=1 SPINEL_GC_STRESS=2`. | False: `sp_marshal_load` roots its source as a String, and the bake passed a plain byte array. Two baked values faulted on the mark path. Fixed in ydah/spinel#13. `make bake-test` now runs each program under the GC's checks too. |
| 4 | A baked Hash keeps its default (`Hash.new(0)`), W8. | A baked `Hash.new(0)` counter, `h["missing"]` against CRuby. | False: the bytes held the default, but the conversion to the typed Hash dropped it (nil for 0). Fixed in ydah/spinel#14, for the four typed Hashes. |

## Rejected

| Hypothesis | How it was checked | Why rejected |
|---|---|---|
| The baked programs are wrong under GC stress. | `test/bake/*.rb` under `SPINEL_GC_VERIFY=1 SPINEL_GC_STRESS=2`. | Same output for all (`wasm_int32` needs the WASI SDK). The later fault (#3) needed two baked values in one program. |
| The bake path has memory errors. | `test/bake` programs built with `-fsanitize=address,undefined`. | No report. The only extra line is ASan's `__asan_handle_no_return` warning on the raise paths, which every Spinel program prints. |
| A baked Hash loses the identity of its String keys. | Bake fuzz with a String shared by a key and a value. | CRuby's own `Marshal.load` gives the same result: a Hash dups and freezes a String key. That is Marshal's meaning, not a bake bug. |
| A static Array shared with a literal of the program is wrong. | `B3` constants and a frozen literal, `equal?`. | Spinel's literals are frozen and shared on purpose (docs/limitations.md of Spinel). B3 points at those literals. |
| A Struct, a Range, a Symbol Array, nested frozen Floats or an empty String bake wrong. | Each baked, output and frozen flags against CRuby, also under the GC's checks. | Same as CRuby. |
| Strings with NUL, non-ASCII, escapes, binary or 300 bytes bake wrong (static, marshal and the Hash of B7). | Each baked; `size`, `bytesize`, `hash`, `ascii_only?`, a Hash lookup and the encoding against CRuby. | Same as CRuby. |

## Spinel bugs found on the way

These are bugs of Spinel, not of the bake. They are in
docs/spinel-workarounds.md and went to the agent that fixes Spinel bugs.

- W9: `[1].tap { |x| x << x }` emits C that does not compile. Bake fuzz,
  seed 21.
- W10: a constant given a method's `["a", h]` with `h = {}` is refused.
  Bake fuzz: 6 of 126 seeds.

## Left open

- A Hash default of another kind than its values (an Integer Hash with a
  String default) is still dropped by the marshal way. A7 takes the kind
  from the right side for it (W8), and a typed Hash cannot hold such a
  default.
- When the compiler's reader reads Hash defaults (W8), the Hash of B7
  (built straight, not loaded) must set the default too.
