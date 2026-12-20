# Contributing

spinel-bake takes pull requests.

## Before a pull request

```sh
make deps   # once, and after a change of SPINEL_COMMIT
make test
```

## Rules

- spinel-bake does not change spinel. A bug of spinel goes to spinel as an
  issue or a pull request, with a small program that shows it.
- A change of what the tool does comes with a test. A test is a program in
  `test/conformance` with a `.rb.expected` file: the output of the baked
  program, or the place and the code of the error (`lib/x.rb:3:
  error[SB0202]`). The comments at the top of `test/conformance/run.rb`
  give the rest. The shape is the shape of the tests of spinel, so that
  they can move there; the compiler's implementation runs the same cases
  (`make conformance-core`).
- Write comments, commit messages and documents in English, in ASCII, in
  short sentences.
- Keep one topic in one pull request. Move the pin of spinel in a commit
  of its own (`make upgrade_spinel`).

## License

MIT, as spinel.
