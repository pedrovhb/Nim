# Let embedding hosts own AST comments through their nodes

## Defect and correction

The default compiler stores comments in `gconfig.comments`, a thread-local
`Table[int, string]` indexed by node address. It does not keep the node alive,
but collection of the node does not remove its comment string or table entry.
Repeated embedded compiler lifetimes can therefore retain comments belonging
to dead nodes. The earlier [retention investigation](ast-comment-retention.md)
confirmed the effect and demonstrated that clearing the whole table destroys
comments on still-live nodes.

Native embedding hosts can now opt into **`-d:nimCompilerOwnedComments`**.
Under this define, `TNode` owns a nullable `ref string` comment box. The existing
`comment` accessors use that storage, and the global side table is absent from
that build. Releasing a node releases its box; another retained node or another
live interpreter keeps its own comments. No process-wide cleanup is performed.

The option belongs to the native host build that compiles the compiler modules.
Passing it only among an interpreter's source defines does not change native
comment ownership. It is independent of `nimCompilerCycleTracking`: node-owned
comments do not themselves make unreachable AST cycles collectible. An ORC
embedding host can use both options, and raw VM regions still require explicit
interpreter disposal.

## Value semantics, mutation, and serialization

The `nfHasComment` presence convention remains in place. Reading a node with no
presence flag yields an empty string. Reading a flagged node with no box also
yields an empty string, matching the default side table's missing-entry behavior.

For a nonempty assignment, the setter allocates and fills a new box before
replacing the old one. It never mutates an existing box. This preserves string
value semantics even when a whole-node assignment has shared a box, and safely
handles `node.comment = node.comment`. Empty assignment releases the box and
clears the flag even if a caller already removed that flag separately.

The copy helpers (`copyNode`, `shallowCopy`, `copyTree`, and
`copyTreeWithoutNode`) already use the accessors. Their behavior is retained.
`transitionNodeKindCommon` previously reconstructed the node while relying on
the unchanged address to preserve its side-table comment. It now explicitly
preserves the owned box in the optional build. All its integer, floating,
sons-bearing, and symbol transition paths share this handling. Resetting the
whole node naturally releases its owned comment.

The NIF serializer accesses comments through `nodeCommentReader` and
`nodeCommentWriter`, which still call the same accessors. The wire-format and
comment-serialization policy are unchanged: ordinary AST comments are omitted,
while the existing symbol documentation path uses those hooks. The focused
regression tests the hook contract; it does not claim a separate complete NIF
file round-trip test.

## Layout and allocation tradeoff

The normal compiler retains its original storage strategy and node layout.
The optional pointer is placed after the case section to avoid an extra
alignment gap. Measured on Linux x86-64 with Nim 2.4.2:

| Native memory manager | Default `sizeof(TNode)` | Owned-comment `sizeof(TNode)` |
| --- | ---: | ---: |
| ORC | 40 bytes | 48 bytes |
| refc | 32 bytes | 40 bytes |

Every node pays one pointer only when the option is enabled. A box is allocated
only for a nonempty comment assignment. Since nodes are much more numerous than
comments, this sparse representation is preferable to the initial inline-string
prototype, which measured 64-byte ORC nodes and 48-byte refc nodes. Replacing a
comment allocates another small box; the old box remains live only while a node
copy still owns it.

This is an ownership correction with an explicit storage cost. It does not
claim a compiler throughput improvement, zero allocation for comment access,
thread-safe concurrent mutation, or constant-memory complete interpreter
lifetimes. Other retained AST objects also retain their owned comments until
their own lifetime ends.

## Native allocation evidence

The standalone probe creates 128 distinct nodes carrying strings slightly
larger than 32 KiB, drops the native sequence references, collects, and repeats
twelve times. A fixed-size sample array avoids measuring growth of the report
itself. Final native occupied bytes were:

| Configuration | Before first round | After twelfth round |
| --- | ---: | ---: |
| ORC, default side table | 20,848 | 4,751,728 |
| ORC, owned boxes | 20,848 | 20,848 |
| refc, default side table with explicit native-root release | 97,424 | 5,756,784 |
| refc, owned boxes with explicit native-root release | 97,424 | 98,544 |

These are native allocator occupied bytes, not RSS. The ORC owned-box samples
return exactly to their initial level after every round. The small refc residual
is flat after the first round; the measurement does not attribute those 1,120
bytes to comment payloads.

A further combined-option control makes each of the 128 commented nodes refer
to itself through its child sequence. With owned comments and AST cycle
tracking, ORC still returns exactly to 20,848 occupied bytes after all twelve
rounds. This checks that collecting an unreachable node cycle also releases its
comment box and string.

The initial refc fixture only allowed its sequence to leave procedure scope.
Conservative stack scanning retained the last batch, making its raw memory
assertion misleading. Explicitly clearing and resetting that native sequence
removes this ambiguity. The same explicit-drop fixture still retains megabytes
with the side table. Both initial and corrected controls are preserved in the
measurement JSON rather than silently replacing the observation.

In the larger regression process, after its interpreter controls, refc retains
74,384 additional bytes in this allocation control (486,208 to 560,592). This
is consistent with conservative retention of a few individual strings and is
small relative to the released four-MiB batch. The final regression allows
128 KiB under refc and 64 KiB under ORC; the default side table exceeds either
allowance by megabytes. The tighter initial failure is preserved in the results.

## Focused regression and reproduction

`tests/compilerapi/tvmcommentownership.nim` checks:

- copied, shallow-copied, filtered, and deep-copied comments;
- comment preservation through node-kind transitions;
- whole-node copies, self-assignment, and replacing one shared box;
- empty assignment, separately cleared presence flags, and whole-node reset;
- the serializer reader/writer hook contract;
- comments on retained nodes from two simultaneously live interpreters after
  each interpreter is independently disposed;
- continued execution of the second interpreter after disposing the first;
- native memory recovery after all source-node references are dropped.

The test matrix covers owned comments under ORC, owned comments under refc,
and owned comments combined with AST cycle tracking under ORC. The pre-fix
regression passed its existing copy/transition/live-node controls and then failed
the native memory-recovery assertion, demonstrating the ownership defect.

All three final matrix configurations passed, each printing
`Compiler node-owned comments passed`. A separate run using the default
side-table representation still failed the memory assertion as expected; its
receipt is [`default-control.json`](../validation/2026-11-14/comment-ownership/default-control.json).

Exact commands, source/compiler hashes, stage results, and output are in
[`comment-ownership/results.json`](../validation/2026-11-14/comment-ownership/results.json).
The isolated allocation and layout measurements are in
[`comment-ownership/measurements.json`](../validation/2026-11-14/comment-ownership/measurements.json),
with [native probe source](../validation/2026-11-14/comment-ownership/measure.nim)
and [reproduction commands](../validation/2026-11-14/comment-ownership/README.md).
The directory date follows the UTC run timestamps; the work began on
13 November 2026 in America/Sao_Paulo.
