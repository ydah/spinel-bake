# spinel-bake

Compute the constants marked `# spinel: bake` at build time, and put their
values into a copy of the source as Ruby literals. The copy compiles with
an unchanged [Spinel](https://github.com/matz/spinel). The program then
does not compute the values at startup, and needs no data file.

```ruby
# lib/kana.rb: a file of definitions only
module Kana
  def self.read(path)
    h = {}
    File.readlines(path, chomp: true).each { |l| k, v = l.split("\t"); h[k] = v }
    h
  end

  # spinel: bake
  TABLE = read(File.join(__dir__, "../data/kana.tsv")).freeze
end
```

```toml
# spin.toml, at the root of the project
[bake]
inputs = ["data/*.tsv"]
```

```sh
bin/spinel-bake app.rb            # writes build/bake/baked
bin/spinel-bake --check app.rb    # and compiles both trees and compares
bin/spinel-bake --suggest app.rb  # lists the constants worth a mark
```

CRuby reads the mark as a comment. spinel-bake is the outside prototype of
build-time constant initialization (`03-build-time-init-design.md`). The
same feature inside the compiler (method 1) is on the branch
`build-time-init` of [ydah/spinel](https://github.com/ydah/spinel/tree/build-time-init).

## What it does

1. Finds the marks with Prism. The file of a marked constant holds
   definitions only (`class`, `module`, `def`, constant writes, `require`,
   `attr_*`, ...); another statement stops it with its line.
2. Refuses the values of the build machine: `ENV`, `ARGV`, `$0`, `Dir.pwd`, `Dir.home`,
   `Time.now`, `rand` and `Random` in the files that stage 0 loads. `[bake]
   allow = ["ENV:NAME", "time", "random"]` lets them through. A value that
   holds the path of the project, such as one built from `__dir__`, stops
   it too.
3. Writes stage 0 (`build/bake/run/RUN/stage0/bake0.rb`; each run has its own directory, kept when it fails): it loads the marked files
   and writes each constant with `Marshal.dump`, and the `frozen?` flag of
   each object. Compiles it with spinel and runs it twice. Two runs that
   give two values stop it.
4. Runs stage 0 under CRuby too, and compares the values (the oracle). A
   difference is a bug of spinel; `oracle_known.txt` of the project
   (`Name<TAB>reason`) lets a known one through.
5. Writes the tree `build/bake/baked`: the files of the project without the
   input files, with the literals in place of the marked right sides.
6. With `--check`: compiles the original and the baked tree, runs both and
   CRuby on both, and compares the outputs.

Stage 0 is cached in `build/bake/cache/v2/KEY`. The key is the hash of
`manifest.json` there: the stage 0 source, the source files and the inputs
by their content, `spinel -v`, the spinel executable, its runtime and
headers (from `spinel --print-build`), the flags passed to spinel,
`[bake] allow`, the CRuby of the oracle and the version of spinel-bake.

What it does not catch: a library that reads the environment inside (the
static check sees the names in the source only; the two runs catch what
changes between runs), and a file read that is not in `inputs` (it is not
in the key of the cache). The compiler's method 1 replaces the C functions
behind these reads in stage 0 and checks every one.

What has no literal: an object of a class of the program, and a value with
shared or cyclic parts. M0 stops on them. Method 1 bakes them.

## Status

| Milestone | Step | Status |
|---|---|---|
| M0 | T1 find the marks, definitions only | done |
| M0 | T2 stage 0 under spinel and CRuby | done |
| M0 | T3 static check and two runs | done |
| M0 | T4 the baked tree of literals | done |
| M0 | T5 compile both trees and compare, no data files | done |
| M0 | T6 oracle against CRuby | done; no difference found |
| M0 | T7 measurements | done: [bench/bake/m0.md](bench/bake/m0.md) |
| M1 | T8 cache by the inputs | done |
| M1 | T9 `--suggest` | done |
| core PR 2 | A1-A5, A8, A10, A12 method 1 in the compiler | done on the branch |
| core PR 2 | A6 Marshal bytes read back into `Mv` (links, cycles, Float, Bignum, Range, objects, frozen flags) | done |
| core PR 2 | A7 the constant's kind from the value | done: the analysis types the constant from the baked value (`--emit-types` shows it); another assignment that widens it stops the build |
| core PR 2 | A9 inputs in the cache and in `spin build` (`[bake]` of `spin.toml`) | done |
| core PR 2 | A11 `spinel bake --suggest` | done |
| core PR 3 | B1-B3 a constant's frozen Array literal as a static object | done |
| core PR 4 | B4 a deeply frozen baked Array as a static object | done |
| core PR 4 | B5 measure, `--bake-mode=marshal\|static\|auto` | done: `auto` takes static whenever it can |
| core PR 4 | B6 a board build | blocked: no board and no newlib toolchain; the host part (section map) is done |
| core PR 4 | B7 a big Hash | done: built straight from its pairs; a static index is the next design |

The measurements in short (Apple M4 Pro, [bench/bake/m0.md](bench/bake/m0.md)):

- The literal of a dictionary of 100000 words took 23.5 minutes to compile.
  The core writes data, not literals: 4 to 7 s.
- A dictionary of 100000 words starts in 10.9 ms baked, against 20.1 ms
  reading its text (60.0 ms with a plain `Marshal.load`).
- A table of 1000000 rows starts in 21 ms as a static object, against
  189 ms with `Marshal.load`, and takes 17 MiB of memory against 107 MiB.

### In the compiler

Branch `build-time-init` of ydah/spinel, at the pin above. `spinel app.rb
--bake-input='data/*'` builds stage 0 with the compiler itself
(`--bake-stage0`), runs it, and writes the value into the C. Stage 0
replaces `getenv`, `time`, `clock_gettime`, `getcwd`, `open` and `fopen`
with checks (`--bake-allow`, `--bake-input`), and refuses `ARGV` and `$0`.
`--bake-verify` runs stage 0 twice. The results are cached by the C of
stage 0, the inputs, the compiler and the options. The compiler reads the
Marshal bytes back, types the constant from the value, and writes a frozen Array as a static object, a Hash of
Strings to Integers from its pairs, and anything else as Marshal bytes
loaded at startup. `spinel bake --suggest` lists the constants worth a mark.
`spin build` reads `[bake]` of `spin.toml`.

`make bake-test` runs 29 checks (`test/bake`). The C of 1538 tests of the
corpus (every 10th, and each that freezes an Array literal) is the same as
on the pin but for the 12 that write a static Array (B3) and 6 that differ
only by a path; those 12, `test/static_frozen_array_const.rb` and
`test/bake_value_kind.rb` pass with and without
`SPINEL_GC_VERIFY=1 SPINEL_GC_STRESS=2`. See `docs/bake.md` and
`docs/internals/bake.md` there.

With `--suggest` in the compiler, this tool is now the prototype only:
its tests stay, and its changes stop.

## Build

Needs CRuby 4.0 (the tool and the oracle) and a C compiler.

```sh
make deps    # clone spinel at SPINEL_COMMIT into ./spinel and build it
make test
make bench   # SPINEL_CORE=path/to/spinel of the branch adds method 1
```

[docs/spinel-workarounds.md](docs/spinel-workarounds.md) lists where this
work goes around a problem of Spinel.

See [docs/development.md](docs/development.md) for the pin, the weekly
check against the master of spinel, and what to do when spinel breaks it.

## License

MIT
