# Development

## The spinel checkout

spinel-bake runs the `spinel` command of a spinel checkout. It does not
link with spinel and does not change it.

- `SPINEL_COMMIT` holds the commit of spinel that the tests pass on.
- `make deps` clones spinel into `./spinel` (git ignores it), checks out
  the pin and builds it.
- `make test` stops when the checkout is not at the pin.
- To use another checkout, set `SPINEL` in `config.mk` (git ignores it).

```make
SPINEL = $(HOME)/src/spinel
RUBY = env RBENV_VERSION=4.0.10 ruby
```

## Moving the pin

`make upgrade_spinel` moves `./spinel` to the master of spinel, builds it,
runs the tests, and writes the commit to `SPINEL_COMMIT`. Commit that
change alone.

## Watching master

The job `spinel-master` of CI runs the tests on the master of spinel every
Monday. It does not fail the run. Run `make check-spinel-master` by hand,
or each night, to see the same. When it fails, find the commit of spinel
with `git bisect` in `./spinel-master`:

```sh
cd spinel-master
git bisect start origin/master $(cat ../SPINEL_COMMIT)
git bisect run sh -c 'make -j8 >/dev/null && cd .. && make test SPINEL=$PWD/spinel-master'
```

## What spinel-bake uses of spinel

Only the command line: `spinel FILE -o OUT`, `--int-overflow=MODE`,
`--link OBJ` (the guard, built with `cc`, or `$CC`), and, for the key of
the cache, `spinel -v` and `spinel FILE --print-build` (the `runtime` and
`include` lines). The guard depends on the C functions that the runtime
calls: `nm -u lib/libspinel_rt.a` of spinel lists them. The programs it compiles use
`Marshal.dump`, `File.binwrite`, `frozen?` and `require_relative`.

## When a change of spinel breaks a check

First look in [spinel-workarounds.md](spinel-workarounds.md): a change of
spinel may fix a listed problem, and its workaround can then go. Add an
entry there for each new workaround.

| Symptom | Cause | What to do |
|---|---|---|
| `stage 0 failed` with a NoMethodError or a compile error in `bake0.rb` | spinel no longer compiles a method stage 0 uses (`Marshal.dump`, `File.binwrite`, `is_a?`, `frozen?`) | Reduce `build/bake/run/RUN/stage0/bake0.rb` (a failed run keeps its directory) and report it to spinel. Change the template `FROZEN_WALK` or the dump lines of `lib/spinel_bake.rb` meanwhile |
| `oracle: NAME: spinel and CRuby give different values` | A builtin method or `Marshal.dump` of spinel answers differently from CRuby | Make the smallest right side that differs, report it to spinel with `spinel diff`, and add `NAME<TAB>reason` to `oracle_known.txt` of the project to go on |
| `oracle: ... different frozen? flags` | spinel freezes a value CRuby does not, or the reverse | As above |
| `the output of spinel, baked differs` | A literal compiles to another value than the one stage 0 computed | Compare the literal in `build/bake/baked` with CRuby's value; a wrong literal is a bug here, a right one a bug of spinel |
| `spinel failed on ...` for the baked tree | spinel refuses a literal (a mix of kinds, a very large one) | Report it; do not bake that constant meanwhile |
| The suggest test lists no times | spinel changed `$stderr.puts` or `Process.clock_gettime` | Check `build/bake/run/RUN/suggest` of a failed run by hand |

## Releasing a change

Run `make test`. CI runs it on Linux with CRuby 4.0.
