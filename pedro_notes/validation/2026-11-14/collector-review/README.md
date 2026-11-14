# Collector review and ORC pruning candidate repair

All commands were run from `/bprojs/nim_repo`. The native compiler was the
maintained release binary built at `385e8c573`; the runtime source used by each
host is separately recorded. Source files and receipts in this directory are
part of the investigation; native products are under ignored
`.build/collector-review/`.

## Records

- `generational-controls.json`: paired interpreter hosts, generational ORC
  enabled/disabled and automatic/manual-only collection. No change in the
  remaining 44.4 MB after twelve interpreter lifetimes.
- `minimal-baseline.json`: initial three-node control; unequal initial ages
  prevent reproduction and both configurations pass.
- `minimal-age-controls.json`: six aging passes still do not reproduce with
  unequal ages; optional live-header inspection explains the age difference.
- `minimal-equal-age.json`: the decisive baseline failure (32,864 bytes remain
  after nine full collections) and `nimOrcNoGen` success.
- `orc-candidate.json`: baseline/candidate runtime source fingerprints.
- `minimal-candidate.json`: the same equal-age fixture reclaims all occupied
  memory with the corrected runtime.
- `pruning-regression-candidate.json`: normal/NoGen focused regression passes;
  also preserves the initial debug attempt missing `nimTypeNames`.
- `selected-collector-regressions.json`: successful debug-with-type-names run
  and six adjacent existing regression runs.
- `pruning-valgrind.json`: successful native heap check, 409 allocations/frees,
  zero outstanding blocks, zero errors.

The generated trace review found cycle-aware traces for the relevant
`TNode`, `TSym`, `TType`, and `TScope` fields. Legacy `TPair`/`TObjectSet`
containers using `RootRef` appeared unused in this workload's source paths and
did not supply an evidenced explanation for the bulk retention. No tracing
or type-erasure correction was made on speculation.

## Reproduction

The focused maintained regression is:

```sh
bin/nim c -r --skipUserCfg --skipParentCfg --mm:orc -d:release \
  --nimcache:.build/collector-review/repro-cache \
  --out:.build/collector-review/repro \
  tests/arc/torc_pruned_candidates.nim
```

The reduced graph is:

```sh
bin/nim c -r --skipUserCfg --skipParentCfg --mm:orc -d:release \
  -d:equalizeAge --nimcache:.build/collector-review/minimal-repro-cache \
  --out:.build/collector-review/minimal-repro \
  pedro_notes/validation/2026-11-14/collector-review/pruned_cycle.nim
```

Add `-d:nimOrcNoGen` for the exhaustive-collector control. The former failing
outcome requires the recorded baseline `lib/system/orc.nim`; the canonical
checkout now contains the repair. No other compiler source changes are required
to reproduce this general runtime defect.
