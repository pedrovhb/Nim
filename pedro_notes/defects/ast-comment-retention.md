# AST comment storage outlives collected nodes

**Status: confirmed retention in the default side-table representation.**
The later [node-owned comment option](ast-comment-ownership.md) provides a
production ownership correction for embedding hosts. The historical reset
measurements below remain diagnostic experiments, not an implementation of
interpreter disposal.

## Source ownership

`compiler/ast.nim` stores comments in the thread-local `gconfig.comments`, a
`Table[int, string]` keyed by `cast[int](node)`. Assigning a nonempty comment
adds a strong string value. Assigning an empty comment explicitly deletes the
entry; ordinary node collection has no matching deletion path. The reader's
`nfHasComment` check protects a newly allocated node from accidentally reading
an old entry at a reused address, but does not reclaim that old string.

The table does not hold a `PNode` reference. This defect concerns retained
comment strings and table storage, and is distinct from compiler AST/symbol/type
cycles. The source already discusses the possibility of cleaning dead entries,
but the current implementation does not perform that cleanup.

The comment source was unchanged from the upstream `b27dcb4f7` baseline during
these measurements. The record retains exact compiler/source hashes.

## Controlled lifetime experiment

Each fresh native process creates, evaluates, calls and destroys twelve
interpreters. The interpreted source allocates a 4,096-element integer sequence
and exposes its length. Local interpreter references leave scope and one
`GC_fullCollect` runs after every lifetime.

A probe-only AST overlay exports table statistics and a table-reset function.
The `retain` mode leaves normal comment storage alone. The `reset` mode discards
the entire comment table after disposal, before collection. A second overlay
removes `acyclic` from only `TNode`, `TSym`, `TType` and `TScope`, matching the
separate cycle-tracking investigation. No canonical AST source was changed by
this lane.

Results recorded on **2026-11-13** are native allocator occupied bytes, not RSS:

| Native memory manager / AST mode | Comment table | After first lifetime | After twelfth lifetime | Mean additional occupied bytes per lifetime, 2–12 |
| --- | --- | ---: | ---: | ---: |
| refc | retained | 879,536 | 4,302,288 | 311,159 |
| refc | reset in probe | 521,824 | 558,704 | 3,353 |
| ORC, normal AST annotations | retained | 7,465,696 | 86,551,248 | 7,189,596 |
| ORC, normal AST annotations | reset in probe | 7,118,832 | 82,946,096 | 6,893,388 |
| ORC, four AST types traced | retained | 3,999,424 | 44,411,920 | 3,673,863 |
| ORC, four AST types traced | reset in probe | 3,652,560 | 40,840,256 | 3,380,700 |

The refc table held **16,329 entries containing 2,081,165 string bytes** after
twelve lifetimes. Resetting it reduced occupied memory by **3,743,584 bytes**
in that comparison, accounting for most of the measured refc growth. The
remaining per-sample growth includes the probe's accumulating JSON records and
other native/compiler state; the experiment does not prove zero residual
retention.

Normal ORC retained 17,482 entries / 2,233,997 string bytes, while the four-type
tracing variant retained 17,323 entries / 2,202,796 string bytes. Their reset
comparisons reduced occupied memory by 3,605,152 and 3,571,664 bytes,
respectively. **The combined ORC treatment is still far from flat:** it retains
40,840,256 occupied bytes after twelve instances and grows by about 3.38 MB per
additional instance in this fixture. Comment storage therefore does not explain
the remaining ORC compiler-graph retention.

All three builds and nine runtime modes completed successfully. An intervening
Computer host restart interrupted the first ORC build; completed refc evidence
was preserved and only unfinished work resumed. The interruption and both
configuration versions are recorded in the JSON.

## Why global reset is not a valid disposal fix

The separate live-node control assigns a comment to a caller-owned `PNode`,
resets the table, and reads the same still-live node again. Its previously
nonempty comment becomes empty. This happened under refc, ordinary ORC and
the four-type tracing variant.

An embedding application can have another live interpreter or retain materialized
`PNode` results after disposing one interpreter. Unconditionally clearing this
process/thread-wide table would silently invalidate those comments. The measured
reset savings are consequently an upper bound on the savings from reclaiming
only genuinely dead-node entries.

A production correction needs comment ownership tied to node lifetime or a
cleanup mechanism that can distinguish live nodes. An explicit embedding option
for node-owned comments would also have to preserve copying behavior and the
comments on retained nodes. No such storage change is made or claimed here.

## Reproduction and evidence

- [Probe source](../validation/2026-11-13/comment-retention/lifetimes.nim)
- [Probe-only overlay configuration](../validation/2026-11-13/comment-retention/config.nims)
- [Build/run instructions](../validation/2026-11-13/comment-retention/README.md)
- [Complete commands, samples, hashes and controls](../validation/2026-11-13/vm-comment-retention.json)

The original combined measurement used a scratch `astdef.nim` overlay. The
reproduction config now recognizes the fork's equivalent
`-d:nimCompilerCycleTracking` option when present, using a fresh overlay directory
to avoid old redirected modules affecting relative imports. This adaptation does
not change the recorded experiment or claim that cycle tracking completely
reclaims an interpreter's compiler state.
