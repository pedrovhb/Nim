# ORC can forget unreachable cycles after generational pruning

## Defect and source-level cause

The ORC runtime in upstream base `b27dcb4f7` performs generational pruning during
ordinary cycle-collection passes. Cells that survived several trial deletions
can be skipped until the next collection epoch. Skipping a child leaves its
incoming edges unaccounted for by the trial deletion. A root that is actually
garbage can consequently remain black because a skipped child still contributes
to its reference count.

Before this correction, `collectCyclesBacon` cleared every candidate root after
the pass, including those conservatively retained black roots. If the last
external owner had already disappeared, no later reference decrement would add
the cycle to the candidate buffer again. Starting a new epoch in
`GC_fullCollect` could not recover it: the buffer no longer contained a root
through which to discover the unreachable cycle.

The bug is in `lib/system/orc.nim`, independently of the compiler AST types or
VM allocator. No malformed reference operations or raw pointers are needed to
reproduce it.

## Minimal reproduction and negative control

The fixture creates a live parent pointing to a two-node cycle. The cyclic nodes
own strings of 10,000 and 20,000 characters. Both children are initially queued
for collection so they begin with the same generation age. Three ordinary
collection passes while the parent remains live then age both children to the
default pruning threshold.

After dropping the parent, another ordinary pass encounters a pruned child and
retains the cycle as black. Nine subsequent full collections cannot reclaim the
cycle on the baseline runtime:

| Configuration | Occupied bytes after the ordinary pass | After nine full collections | Candidate roots at end |
| --- | ---: | ---: | ---: |
| Baseline ORC, equal-aged children | 32,864 | 32,864 | 0 |
| Baseline with `-d:nimOrcNoGen` | 0 | 0 | 0 |
| Corrected ORC, equal-aged children | 53,344 | 0 | 0 |
| Corrected with `-d:nimOrcNoGen` | 0 | 0 | 0 |

The corrected ordinary pass also retains its candidate-buffer allocation;
that explains its larger temporary occupied count. The next full collection
reclaims both the cycle and the empty buffer.

The original three-node attempt without age equalization did not reproduce the
bug, even after six aging passes. Header inspection explained why: one child
started a generation ahead and was pruned before its peer reached the threshold.
The equal-age control makes the necessary state explicit; it is not a timing or
allocation-layout accident. These initial negative controls are preserved.

The complete reproducer is
[`pruned_cycle.nim`](../validation/2026-11-14/collector-review/pruned_cycle.nim).
The baseline failing run enables `-d:equalizeAge`; the optional
`inspectOrcHeader` switch only diagnoses the default native ORC header layout and
is not required by the regression or repair.

## Correction

`GcEnv` records whether `markGray` skipped a pruned edge. When that happens,
the collector conservatively preserves black candidate roots for a later pass.
It compacts those roots in place and updates every retained cell's positive
`rootIdx`. Roots whose color qualifies for collection follow the existing
`collectColor` path and are never added to the retained prefix.

The compacted length is installed before invoking destructors. This ordering is
essential because destructors can unregister a retained root, register another
cycle candidate, or do both. Keeping valid indices allows the existing
swap-with-last `unregisterCycle` operation to remain correct. The implementation
does not keep a separate list of raw pruned-child pointers that could become
dangling while destructors execute.

An ordinary collection can now legitimately leave deferred candidates in the
buffer. The debug check in `GC_runOrc` verifies their indices instead of asserting
that the buffer must be empty. `GC_fullCollect` starts a fresh pruning epoch and
retraces the preserved candidates. Its documentation now describes that behavior
instead of calling it an alias for `GC_runOrc`.

The correction is conservative: if any edge was pruned during the pass, it may
retain unrelated live black candidates until an unpruned pass or ordinary
reference-count destruction removes them. It does not add counted ownership to
those cells. The regression covers an intervening last-reference destruction
and destruction occurring inside the collector's free loop.

## Regression and executed checks

[`tests/arc/torc_pruned_candidates.nim`](../../tests/arc/torc_pruned_candidates.nim)
runs four rounds containing:

- An unreachable aged cycle that becomes collectible by full collection.
- A retained live cycle whose values survive collection.
- A retained candidate released before full collection, exercising unregister.
- A destructor that unregisters a retained candidate and creates a fresh cyclic
  candidate during the same free loop; the new candidate survives until its own
  collection.

The normal ORC and `nimOrcNoGen` matrices both passed, printing
`ORC pruned candidates remain collectible`. Debug logging with
`-d:nimArcIds -d:nimTypeNames` also passed and verified the retained-root indices.
An initial debug attempt omitted type names and failed in existing debug logging
when it called `strstr` on a null descriptor name; that configuration failure is
recorded separately from the successful debug control.

The original equal-age minimal fixture passed with the corrected runtime and
returned its occupied memory to zero. Six adjacent existing regressions passed:
`torc_basic_test`, `tdestroy_in_loopcond`, `t26172`, `torc_selfcycles` (including
`nimStressOrc`), `tcustomtrace`, and `tunref_cycle`.

A `-d:useMalloc --debuginfo:on` build of the new regression ran under Valgrind
3.26.0: **409 allocations, 409 frees, zero blocks in use at exit, and zero reported
errors**. This check specifically exercises compaction, unregistration, and
destructor-added candidates with native heap validation.

Commands, complete outputs, and source fingerprints are in the
[`collector-review` records](../validation/2026-11-14/collector-review/README.md).
These are focused Linux x86-64 C-backend checks, not a whole-platform claim.

## Relationship to the VM metadata investigation

This is a real general collector defect found during the VM investigation, but
it does **not** explain that workload's remaining bulk retention. Paired native
hosts with AST cycle tracking produced exactly the same occupied-memory samples
with and without generational pruning: 44,418,496 bytes after twelve interpreter
lifetimes, with 444,888 freed cyclic objects. Disabling automatic collection
during each lifetime and collecting only after disposal likewise left about
44.4 MB. The controls use fixed-size sample storage to avoid growing a JSON
result structure during measurement.

Those negative controls are preserved in
[`generational-controls.json`](../validation/2026-11-14/collector-review/generational-controls.json).
The compiler metadata and comment-ownership investigations remain separate.

The root coordinator also identified candidate-prefix loss in
`GC_partialCollect`; that is a different defect with its own reproducer and
commit. This pruning correction does not claim to fix partial-collection prefix
handling.
