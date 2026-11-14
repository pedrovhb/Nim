# Partial ORC collection discards older cycle candidates

## Defect

`GC_prepareOrc()` returns the current candidate-buffer boundary. A subsequent
`GC_partialCollect(boundary)` selects the suffix added after that boundary for
trial deletion. The collector marked and scanned only that suffix, but its
cleanup loop removed every candidate, including untouched older candidates.
An older unreachable cycle could therefore lose the only buffered entry that
made it discoverable. Later `GC_fullCollect()` calls did not recover it.

This is independent of generational pruning. The minimal reproduction disables
generations with `-d:nimOrcNoGen`, creates an older unreachable two-node cycle,
takes the boundary, and invokes partial collection with an empty suffix.

| Observation | Before | After |
| --- | ---: | ---: |
| Candidates at the boundary | 1 | 1 |
| Candidates after empty-suffix partial collection | 0 | 1 |
| Native occupied-byte delta after full collection | 41,056 | 0 |

The saved baseline uses the maintained library immediately after the separate
generational-pruning repair, with `lib/system/orc.nim` SHA256
`f2295be63fc7e9d8009f74e797c7d50510666635ab722d71999ff691b2721599`.
It is not presented as a pristine-upstream measurement. Both runs use the same
native compiler and probe; the library correction is compiled into each probe.

## Repair and invariants

Preserve black prefix candidates as well as black candidates deferred by
pruning. Compact them in place and update each positive `rootIdx` before any
destructor can unregister or append a candidate.

The prefix is not preserved indiscriminately: an older node reached through
the selected suffix may already have participated in trial deletion. White or
gray prefix nodes must still be collected, otherwise their reference counts
would remain in a transient state. The retained predicate therefore requires
both prefix membership (or pruning) and the black color.

The public helper comments now describe the saved boundary and preservation of
older candidates. This change does not add new callers or change when automatic
collection runs. No production compiler caller of the partial-collection API
was found during this investigation, so this defect is not claimed to explain
the interpreter's large per-lifetime growth.

## Regression and validation

`tests/arc/torc_partial_candidates.nim` checks an older garbage cycle alongside a
newer disjoint cycle, an empty suffix, live prefix candidates, a zero boundary,
and graphs connecting prefix and suffix candidates. The crossing cases exercise
both the gray shortcut and normal white scan, and assert collection immediately
after the partial pass. The normal-scan case compacts two live prefix candidates,
releases one before full collection, and keeps the other alive through that
collection to expose stale indices or dangling candidate entries. Destructor
counts enforce exactly-once cleanup and retained payloads remain valid.

The final strengthened regression passes with default ORC, `nimOrcNoGen`,
`nimArcIds` plus `nimTypeNames`, and `useMalloc`. Valgrind on the malloc-backed
case reports 77 allocations, 77 frees, zero bytes in use at exit, and zero
errors. The original minimal probe also reports zero retained bytes after the
repair. Measurements were recorded on 2026-11-14 UTC (2026-11-13 locally).

```sh
bin/nim c -r --mm:orc --skipUserCfg tests/arc/torc_partial_candidates.nim
bin/nim c -r --mm:orc -d:nimOrcNoGen --skipUserCfg tests/arc/torc_partial_candidates.nim
```

## Evidence

- [Minimal reproduction](../validation/2026-11-14/integration/partial_prefix.nim)
- [Before the partial-prefix correction](../validation/2026-11-14/integration/partial-prefix-baseline.json)
- [Final matrix, source hashes, and Valgrind output](../validation/2026-11-14/integration/partial-prefix-validation.json)
- [Separate generational-pruning defect](orc-pruned-cycle-candidates.md)
