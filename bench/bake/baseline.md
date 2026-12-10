# Baseline: the examples as they are

The three examples of `bench/bake` without baking, built by spinel at
`SPINEL_COMMIT` (c37cf0644), on an Apple M4 Pro, macOS, Apple clang 21.
The startup time is the wall time of a whole run, the median of 11 runs.
`make bench` writes this table and the one of `m0.md`.

| Example | Build time (s) | Binary (KiB) | Startup (ms) |
|---|---|---|---|
| dict (10000 words) | 0.7 | 398 | 9.59 |
| dict (100000 words) | 0.3 | 398 | 20.59 |
| dict (1000000 words) | 0.3 | 398 | 273.90 |
| table (10000 rows) | 0.4 | 433 | 8.11 |
| config (1000 sections) | 0.3 | 505 | 8.04 |

The data files: `ruby bench/bake/gen.rb WORDS ROWS SECTIONS` writes them
(git does not keep them).
