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
2. Refuses the values of the build machine: `ENV`, `ARGV`, `$0`, `Dir.pwd`,
   `Time.now`, `rand` and `Random` in the files that stage 0 loads. `[bake]
   allow = ["ENV:NAME", "time", "random"]` lets them through.
3. Writes stage 0 (`build/bake/bake0/bake0.rb`): it loads the marked files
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

Stage 0 is cached in `build/bake/cache`, by the source files, the inputs,
`spinel -v`, `--int-overflow` and `[bake] allow`.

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
| core PR 2 | A1-A5, A7-A10, A12 method 1 in the compiler | done on the branch (A9.3 `spin` not done), see below |
| core PR 2 | A6 Marshal reader into `ct_value` | not done: the kind comes from inference (A7) instead |
| core PR 2 | A11 `spinel bake --suggest` | not done: stays in this tool |
| core PR 3, 4 | B1-B6 method 2 (static objects) | not done; B6 also needs a board |
| core PR 4 | B7 measure the load of a big Hash | done: [bench/bake/m0.md](bench/bake/m0.md) |

The measurements in short (Apple M4 Pro): a small table (10000 entries)
starts in 5.7 to 6.1 ms as literals and 6.8 to 8.6 ms with method 1,
against 8.0 to 9.6 ms; but the literal of a dictionary of 100000 words took
23.5 minutes to compile, and method 1 loads a big Hash slower than the
original reads its text (58 ms against 21 ms at 100000 words), because
`Marshal.load` builds a general Hash first.

### Method 1 in the compiler

Branch `build-time-init` of ydah/spinel, at the pin above. `spinel app.rb
--bake-input='data/*'` builds stage 0 with the compiler itself
(`--bake-stage0`), runs it, and writes the Marshal bytes into the C. Stage 0
replaces `getenv`, `time`, `clock_gettime`, `getcwd`, `open` and `fopen`
with checks (`--bake-allow`, `--bake-input`), and refuses `ARGV` and `$0`.
`--bake-verify` runs stage 0 twice. The results are cached by the C of
stage 0, the inputs, the compiler and the options. `make bake-test` runs
16 checks (`test/bake`); the C of 703 tests of the corpus (every 20th) is
the same as on the pin. See `docs/bake.md` there.

Not done there: A6 (a Marshal reader into `ct_value`; the kind comes from
the right side's inference instead, A7), `spin` reading `[bake]` of `spin.toml`
(A9.3), A11, and method 2 (B1-B7). B6 needs a board.

## Build

Needs CRuby 4.0 (the tool and the oracle) and a C compiler.

```sh
make deps    # clone spinel at SPINEL_COMMIT into ./spinel and build it
make test
make bench   # SPINEL_CORE=path/to/spinel of the branch adds method 1
```

See [docs/development.md](docs/development.md) for the pin, the weekly
check against the master of spinel, and what to do when spinel breaks it.

## License

MIT
