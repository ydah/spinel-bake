# Changelog

## 0.2.0 (unreleased)

- The spec of the mark, `docs/spec.md`, and the conformance tests shared
  with the core (`test/conformance`).
- Numbered errors with a hint (`SB0101` to `SB0504`), `explain CODE`, and
  `--format=json`.
- Stage 0 runs on a snapshot of its files and inputs, with a guard linked
  into it that stops the reads of the build machine, and a scrubbed
  environment. The static check only warns.
- `[bake]` of `spin.toml` is read strictly; `mode` chooses the form.
- A big value is packed, a value with a cycle or objects is loaded by
  Marshal; `spinel --emit-types` checks the kind of a packed constant.
- The cache is keyed by the content of the toolchain, the flags, the guard
  and the oracle, names what changed on a miss, and is locked per key.
  Each run has its own directory.
- The commands `check`, `suggest --apply`, `cache status|explain|prune`
  and `doctor`. In a project of spin, the flags come from `spin flags`.

## 0.1.0

- The prototype: `# spinel: bake` as Ruby literals in a copy of the
  source (M0), the cache by the inputs and `--suggest` (M1).
