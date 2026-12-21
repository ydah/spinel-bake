# spinel-bake

Compute the constants marked `# spinel: bake` at build time, and put their
values into a copy of the source as Ruby. The copy compiles with an
unchanged [Spinel](https://github.com/matz/spinel). The program then does
not compute the values at startup, and needs no data file.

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
bin/spinel-bake app.rb                  # writes build/bake/baked
bin/spinel-bake check app.rb            # and compiles both trees and compares
bin/spinel-bake suggest app.rb          # lists the constants worth a mark
bin/spinel-bake suggest --apply app.rb  # marks them, bakes and checks
bin/spinel-bake cache explain app.rb    # would it bake from the cache? what changed?
bin/spinel-bake cache status|prune      # the entries of the cache
bin/spinel-bake explain SB0201          # the text of an error code
bin/spinel-bake doctor                  # checks spinel, the C compiler, CRuby
```

`--format=json` writes the diagnostics as JSON lines; `--mode` forces the
form of the values; `--spinel-flags` passes more flags to spinel. In a
project of spin (`spin.toml` with `[package]`), the flags come from
`spin flags`, and `spin.lock` and the files of `spin flags --deps` are in
the key of the cache.

CRuby reads the mark as a comment. [docs/spec.md](docs/spec.md) says what
the mark means. spinel-bake is the reference implementation of it, outside
the compiler; the same feature inside the compiler (the core) is on the
branch `build-time-init` of
[ydah/spinel](https://github.com/ydah/spinel/tree/build-time-init). The
conformance tests (`test/conformance`) check both.

## What it does

1. Finds the marks with Prism. The file of a marked constant holds
   definitions only (`class`, `module`, `def`, constant writes, `require`,
   `attr_*`, ...); another statement stops it with its line.
2. Refuses `ARGV` and `$0` in the files that stage 0 loads, and warns of
   `ENV`, `Time.now`, `rand`, `Random`, `Dir.pwd` and `Dir.home` there.
3. Copies the Ruby files of stage 0 and the input files into a snapshot,
   a directory of a random name in `build/bake/run/RUN` (each run has its
   own directory, kept when it fails). Stage 0 loads the marked files of
   the snapshot and writes each constant with `Marshal.dump`, and the
   `frozen?` flag of each object.
4. Compiles stage 0 with spinel and links the guard into it
   (`lib/spinel_bake/guard.c`, `spinel --link`). The guard replaces the C
   functions through which a program reads the build machine: the
   environment, the time, random numbers, the working and home
   directories, files that are not inputs and their attributes and
   listings, the host name, commands and the network. Stage 0 starts with
   the variables of `[bake] allow = ["ENV:NAME", "time", "random"]` and
   those of `SPINEL_` only. A read that is not allowed stops it with the
   constant it was computing.
5. Runs stage 0 twice. Two runs that give two values stop it; a constant
   that read an allowed time or random number is left out. A value that
   holds the path of the project or of the snapshot, such as one built
   from `__dir__`, stops it too.
6. Runs stage 0 under CRuby too, and compares the values (the oracle). A
   difference is a bug of spinel; `oracle_known.txt` of the project
   (`Name<TAB>reason`) lets a known one through.
7. Writes the tree `build/bake/baked`: the files of the project without the
   input files, with the values in place of the marked right sides. A
   small value is a literal; a big Array or Hash of Integers, Floats or
   Strings is packed (its bytes in one String literal, unpacked at
   startup); a value with a cycle or objects of the program is loaded by
   `Marshal.load` (spec, section 8). `[bake] mode` or `--mode` forces one.
   `spinel --emit-types` checks that a packed constant keeps its kind.
8. With `--check`: compiles the original and the baked tree, runs both and
   CRuby on both, and compares the outputs.

Stage 0 is cached in `build/bake/cache/v2/KEY`. The key is the hash of
`manifest.json` there: the stage 0 source, the source files and the inputs
by their content, `spinel -v`, the spinel executable, its runtime and
headers (from `spinel --print-build`), the flags passed to spinel,
`[bake] allow`, the guard, the CRuby of the oracle and the version of
spinel-bake. A miss names the parts that changed since the last bake.

What it does not catch: a read through a system call that does not go
through the C library, and a read that a C function of the list does not
make. The two runs and the search for the paths stay for them.

What cannot be baked: a value that `Marshal.dump` refuses, such as a Proc,
an IO or a Hash with a default proc.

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
| M0 | the spec, error codes, conformance tests shared with the core | done: [docs/spec.md](docs/spec.md) |
| M0 | the guard and the snapshot of stage 0 | done |
| M0 | packed and marshal forms, the kind check | done: packed builds 100000 words in 4.6 s ([bench/bake/m0.md](bench/bake/m0.md), round 3) |
| M0 | the differential fuzz against CRuby (`make fuzz`, nightly in CI) | done |
| M0 | the gem, `check`, `suggest --apply`, `cache`, `explain`, `doctor`, `--format=json`, projects of spin | done |
| core PR 2 | A1-A5, A8, A10, A12 method 1 in the compiler | done on the branch |
| core PR 2 | A6 Marshal bytes read back into `Mv` (links, cycles, Float, Bignum, Range, objects, frozen flags) | done |
| core PR 2 | A7 the constant's kind from the value | done: the analysis types the constant from the baked value (`--emit-types` shows it); another assignment that widens it stops the build |
| core PR 2 | A9 inputs in the cache and in `spin build` (`[bake]` of `spin.toml`) | done |
| core PR 2 | A11 `spinel bake --suggest` | done |
| core PR 2 | stage 0 under the guard of this tool, its codes, two runs, the root (SB0105) | done on the branch: `make conformance-core` passes |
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
(`--bake-stage0`), runs it twice, and writes the value into the C. Stage 0
links the guard of this tool (`lib/spinel_bake_guard.c` there is
`lib/spinel_bake/guard.c` here) and stops with the codes of
[docs/spec.md](docs/spec.md); it refuses `ARGV` and `$0` too. The results
are cached by the C of stage 0, the guard, the inputs, the compiler and the
options. The core passes the conformance tests (`make conformance-core`),
also under the checks of the GC and with the compiler under ASan, but for
the three differences of section 10 of the spec. The compiler reads the
Marshal bytes back, types the constant from the value, and writes a frozen Array as a static object, a Hash of
Strings to Integers from its pairs, and anything else as Marshal bytes
loaded at startup. `spinel bake --suggest` lists the constants worth a mark.
`spin build` reads `[bake]` of `spin.toml`.

`make bake-test` runs 31 checks (`test/bake`). The C of 1538 tests of the
corpus (every 10th, and each that freezes an Array literal) is the same as
on the pin but for the 12 that write a static Array (B3) and 6 that differ
only by a path; those 12, `test/static_frozen_array_const.rb` and
`test/bake_value_kind.rb` pass with and without
`SPINEL_GC_VERIFY=1 SPINEL_GC_STRESS=2`. See `docs/bake.md` and
`docs/internals/bake.md` there.

## Install

```sh
gem install spinel-bake   # needs CRuby 4.0, spinel and a C compiler
spinel-bake doctor
```

## In CI

Keep `build/bake/cache` between the runs: stage 0 runs only when what it
depends on changed. The key of spinel-bake is in the cache itself, so the
key of the CI cache only has to be new for each run. This job of
GitHub Actions bakes, checks and builds `app.rb` (`.github/workflows/ci.yml`
runs the same steps on `test/conformance/bake`):

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          persist-credentials: false
      - uses: ruby/setup-ruby@d04e0ade5751d863a3a446549819cebffb0a6973 # v1.349.0
        with:
          ruby-version: "4.0"
      # Install spinel here, as your project does; it must be on PATH.
      - uses: actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
        with:
          path: build/bake/cache
          key: bake-${{ runner.os }}-${{ github.sha }}
          restore-keys: bake-${{ runner.os }}-
      - run: gem install spinel-bake
      - run: spinel-bake check app.rb
      - run: spinel build/bake/baked/app.rb -o app
```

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
