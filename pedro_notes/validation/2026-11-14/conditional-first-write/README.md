# First-write ownership validation, 2026-11-14

The defect and correction are documented in
`../../../defects/conditional-first-write.md`.

## Results

| Check | Before | Corrected |
| --- | --- | --- |
| Four conditional ownership pairs | 4 of 8 payloads destroyed | 8 of 8 destroyed |
| Ordinary pointer-alias assignment under ARC | 1 of 2 payloads destroyed | 2 of 2 destroyed |
| Focused regression, ARC/ORC with goto/setjmp | Ownership assertion fails | All four pass |
| `tproveinit` and `tlet` | Existing positive controls | Both pass |
| `tuninit1` and `tinitchecks_v2` diagnostics | Four expected warning lines | Identical warning lines |

The tested compiler is
`/bprojs/nim_repo/.build/metadata-roots/install/bin/nim-ownership-fixes`, SHA256
`61fa7c60a819974bac46559f0c479a0a2c228e11926f4ed935522e0398e537b0`.
It includes the return correction, the first-write correction, and a candidate
constructor-staging correction. The first-write regression uses no throwing
constructor fields. Its passing results do not certify that independent path.

`compiler/sempass2.nim` tested SHA256:
`42f10639eefa9ab61a7c3d826a720a591ecde93560c084a9d09c13ac482ea321`.

## Files

- `minimal-baseline.json`: identical conditional ownership loss in the maintained
  compiler and return-only candidate. The exact source is
  `../return-review/conditional_assignment.nim`.
- `pointer_alias.nim` and `pointer-alias-baseline.json`: independent ARC proof of
  ownership loss through an ordinary `addr` alias, copied from the reviewer.
- `regression-baseline-initial.json`: first conditional regression snapshot.
- `regression-baseline.json`: final focused regression baseline with the address
  case and ARC category warning settings.
- `regression-candidate.json`: all four final ARC/ORC and exception-mode entries,
  with compiler and relevant source hashes.
- `minimal-candidate.json`: corrected conditional and pointer-alias controls.
- `diagnostic-baseline.json` and `diagnostic-candidate.json`: exact warning
  comparisons; both checks succeed.
- `selected-initialization-tests.json`: the two existing positive initialization
  regressions.
- `diagnostic-initial-attempt.json`: a setup attempt that disabled the system
  configuration without adding its standard-library search paths, so `strutils`
  could not be imported. It is not a compiler-behavior regression. The corrected
  commands add the canonical configuration's library paths explicitly.
- `manifest.json`: frozen inventory and source hashes for coordinator handoff.

Full commands and output are retained in each receipt. Standalone probes disable
user, project, and parent configuration to keep the two compiler locations
comparable. The initialization controls also receive the canonical system
configuration's standard-library paths explicitly.

For a normal configured checkout, the focused regression can be repeated with:

```sh
bin/nim c -r --mm:orc --exceptions:goto tests/arc/tconditional_first_write.nim
bin/nim c -r --mm:arc --exceptions:setjmp tests/arc/tconditional_first_write.nim
```

Use the candidate compiler path above until the coordinator installs the final
self-hosted compiler. The maintained baseline is not a pristine-upstream binary;
the receipts identify the exact binaries rather than relying on `NimVersion`.
