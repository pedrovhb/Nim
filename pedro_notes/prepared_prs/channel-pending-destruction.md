# Proposed PR: destroy pending built-in channel messages on close

## Status and branch

Prepared and independently reviewed; committed locally. No branch was pushed and no upstream PR, issue, or comment was created.

| Item | Value |
| --- | --- |
| Branch | `fix/channel-pending-destruction` |
| Worktree | `/bprojs/nim_pr_worktrees/channel-pending-destruction` |
| Base | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` |
| Head | `c9c44e3860a8d73051a37b004bacd02b9108aa49` |
| Target | `nim-lang/Nim`, `devel` |
| Commit title | `Destroy pending channel messages on close` |
| Change | One production routine, two focused regression files, one compatibility changelog entry |
| Diff | 4 files, 147 additions, 1 deletion; production source is 9 additions and 1 deletion |
| Working tree | Clean after commit |

The final commit and all four content hashes are recorded in [commit.json](channel-pending-destruction/commit.json). The source and tests match the hashes in the authoritative [validation-final.json](channel-pending-destruction/validation-final.json) and [codegen.json](channel-pending-destruction/codegen.json). The changelog was added after validation without changing tested code or tests.

## Confirmed problem and intended ownership

Under ARC and ORC, successful built-in channel sends transfer ownership into the queue. Closing a channel with pending messages previously freed the raw buffer without destroying those messages. A move-only token with a visible destructor therefore remained undestroyed; managed fields and resource-owning payloads could lose their cleanup. Explicitly receiving the same token before close destroyed it normally. The reproducer has no concurrent users and satisfies `close`'s existing precondition. The [initial investigation](../runtime_generics/channel-ownership.md) records the original reduced cases and ownership observations.

The source trace is localized to [channels_builtin.nim at the base revision](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/lib/system/channels_builtin.nim): destructor-mode `send` takes `sink TMsg`, successfully copies its bytes into the ring, and calls `wasMoved(msg)` on the sender. The channel becomes the owner. `rawRecv` transfers one live entry into a destination and advances `head`; consumed slots retain stale bytes. `close[TMsg]` previously delegated straight to untyped `deinitRawChannel`, whose destructor-mode branch released the allocation without traversing messages. This explains missing destruction without relying on a leak-size estimate or a concurrency hypothesis.

The documented promise to free associated resources supports closing the remaining ownership at typed `close[TMsg]`. The module introduction recommends the separate `nim-lang/threading` library for ARC/ORC; this PR nevertheless repairs the built-in implementation's explicit destructor-mode path. It does not establish or fix an issue in that external library.

## Implementation and correctness

The patch drains only live pending elements under `defined(gcDestructors)`, using the existing `rawRecv` operation, and explicitly destroys each typed temporary before freeing the raw channel. The refc region/deep-copy path keeps its existing body. No compiler source is changed.

### Live entries, move-only values, and storage

`c.count` is the existing unsigned `tail - head` count. `rawRecv` uses the queue's existing capacity mask and advances `head`, so cleanup follows the same live range as normal receiving. It does not scan allocated capacity, revisit consumed stale slots, or introduce independent ring arithmetic. Growth, wrap, growth after wrap, and drained queues have separate assertions in the regression. Counter arithmetic is reused rather than replaced; this is source reasoning about wrap behavior, not a claim that tests perform machine-word-many operations.

A fresh typed `msg` exists for each iteration. Byte transfer into it invokes no copy hook, and the test's `=copy` is an error. A correctly typed local also avoids assuming that the raw buffer meets alignment requirements for directly treating every buffer slot as a `TMsg` object.

`zeroDefault(TMsg)` creates zero storage without evaluating field defaults. Ordinary default initialization would create a value immediately before raw overwrite; a `noinit` variable still rejected `.requiresInit.` payloads in a development probe. The narrow `UnsafeDefault` push/pop covers only creation of storage that `rawRecv` fully initializes before the destructor sees it. The final regression includes a required-init object with a nonzero field default and passes with `--warningAsError:UnsafeDefault` under both ARC and ORC, including the C++ backend.

`typeInfo(msg)` does not read a potentially invalid zero representation. `compiler/ccgexprs.nim::genGetTypeInfo` obtains `e.secondSon.typ` and emits static type metadata via `genTypeInfoV1`; the [environment record](channel-pending-destruction/environment.json) preserves that source excerpt. All six inspected C close bodies, covering the three payload shapes under ARC and ORC, use a static descriptor, copy the whole value via `rawRecv`, then make one destructor call. There is no field-default construction or pre-receive payload inspection in those bodies.

### Explicit destruction and effects

`close` is marked `.nodestroy.` and calls `=destroy(msg)` explicitly. This prevents implicit second cleanup and makes the call visible to ordinary effect checking. It also avoids introducing a user `=wasMoved` hook solely to suppress a second cleanup. There are no other owning parameters or locals in this small routine needing automatic destruction.

This choice resolved a concrete review finding. A first candidate relying solely on scope-exit destruction accepted a destructor that accesses a global `seq`, even in full reachable `nim c --compileOnly` compilation. The explicit call rejects that same payload because `close` retains its existing `gcsafe` boundary. The separate compile regression requires that rejection and fails on the unpatched library. The decisive probes are preserved in [effect-compile.json](channel-pending-destruction/effect-compile.json) and [effect-explicit-nodestroy.json](channel-pending-destruction/effect-explicit-nodestroy.json). Earlier `nim check` or unreachable-function probes are development evidence, not substitutes for that full compilation.

The compatibility consequence is intentional and observable: a message destructor inferred as GC-unsafe can make a formerly accepted `close` instantiation fail. This is stated in the changelog and proposed PR body. The patch does not claim that the effect system proves arbitrary nested hook behavior safe. A deliberately raising destructor still compiles with Nim's existing `Effect` warning at the destructor's own implicitly non-raising declaration; this work does not change that diagnostic policy or claim a universal no-throw guarantee. Exceptional user hooks and reentrant mutation of the same channel are outside the validated behavior.

### Runtime scope and cost

Destructors now run on the closing thread, after the application has ensured that no thread accesses or waits on the channel, as the existing contract requires. The change adds no synchronization, blocking receive, wakeup protocol, or concurrent-close semantics.

Closing a queue with pending items is now linear in the pending count, plus payload destruction work. The simple loop also visits pending trivial types. Empty and drained close, send/receive paths, and refc region cleanup retain their implementation. No benchmark or trait-based optimization is proposed in this PR.

Reopening was investigated separately and already passed on the baseline. It is a passing lifecycle control here, not another defect or an additional fix; see the [separate assessment](channel-reopen-buffer/assessment.md).

## Regression and validation evidence

The tests follow the repository's `tests/<category>/t*.nim` convention, leading Testament specification, independent blocks, and `doAssert` style. A copy of each exact committed test is retained as [regression.nim](channel-pending-destruction/regression.nim) and [regression-effects.nim](channel-pending-destruction/regression-effects.nim).

The runtime regression's nine cases cover empty, one pending, growth, wrap with consumed slots, growth after wrap, fully drained, bounded failed `trySend`, nested `ref`/`seq`/`string` payloads, and required initialization with a nonzero field default. The failed-send block verifies sender destruction independently before close. Every expected token ID has an exact destruction count, so repeated destruction cannot be hidden by a total count alone.

| Check | Baseline | Final patch |
| --- | --- | --- |
| Runtime regression, ARC / ORC, C | Both fail the first pending-token assertion | Both pass |
| Effect regression, ARC / ORC, C | Both fail `not compiles` because unsafe close is accepted | Both pass |
| Runtime regression with `--warningAsError:UnsafeDefault`, ARC / ORC | Not used as the baseline command | Both pass, no warnings |
| Same runtime regression, C++, ARC / ORC | Not rerun | Both pass, no warnings |
| Existing `tests/threads/tchannel_mpmc.nim`, ORC / refc | Existing control | Both pass, `ok` |
| Existing `tests/threads/ttryrecv.nim`, refc | Existing control | Passes |
| Reopen/lifetime control, ARC / ORC / refc | Separately confirmed passing by parent | All pass |
| Final diff whitespace check | — | Passes |

The MPMC test exercises existing producers/consumers with bounded capacities 1 and 2, joins threads before close, and reopens the channel. No concurrent-close race was added: it would violate the documented contract rather than validate this fix.

All exact commands, working directories, exit statuses, stdout, and stderr are in [validation-final.json](channel-pending-destruction/validation-final.json). It deliberately excludes rejected development variants. [validation.json](channel-pending-destruction/validation.json) retains the full development history, including invalid field-default experiments and the earlier cleanup shapes; those failures are not failures of the final patch.

The reused compiler is `/bprojs/nim_repo/bin/nim`, Nim 2.4.1, Linux amd64, built from `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`; SHA256 is `8c302d617d4ba816324d39463ff48d6567d6a381b5e2a2273c0caef93618bd37`. Baseline and fixed tests use the same binary and explicit different `--lib` paths, so the test checks the patched stdlib without rebuilding the compiler. User/parent configuration and Nimble paths were disabled in the recorded commands.

A representative final command is:

```sh
/bprojs/nim_repo/bin/nim c --threads:on --mm:orc \
  --skipUserCfg --skipParentCfg --noNimblePath --hints:off \
  --lib:/bprojs/nim_pr_worktrees/channel-pending-destruction/lib \
  --nimcache:/bprojs/nim_repo/pedro_notes/prepared_prs/channel-pending-destruction/.build/final-explicit-orc-cache \
  --out:/bprojs/nim_repo/pedro_notes/prepared_prs/channel-pending-destruction/.build/final-explicit-orc \
  --warningAsError:UnsafeDefault -r \
  /bprojs/nim_pr_worktrees/channel-pending-destruction/tests/parallel/tchannelclose.nim
```

These are targeted direct compiler executions with repository test metadata, not a full Testament category run, full test suite, compiler bootstrap, or cross-platform validation. The codegen inspection supports the lifetime argument; it is not a proof of every user-defined payload. Resource observations count destructor invocations and IDs, not leaked byte totals.

## Upstream fit, review, and PR division

The [upstream check](channel-pending-destruction/upstream.json), observed 2026-11-10 at 20:30 UTC, found live `devel` at the same base and byte-identical channel source. Two bounded issue searches for channel close/destruction and memory leaks found no verified exact open duplicate. This is not an exhaustive novelty claim; no issue-closing keyword is proposed. Check for new work immediately before submission.

The [contribution guidance](../upstream/CONTRIBUTING.md) supports a small branch targeting `devel`, a descriptive title, a failing-before/passing-after regression, relevant-only changes, and explicit compatibility discussion. The checked-in contribution guide asks for a changelog entry for compatibility changes; the five-line addition records closing-thread destruction and inferred GC-unsafe hook rejection. It accompanies an implementation fix and does not make this a documentation-only proposal. No new public API, RFC, broad compiler target, or cleanup refactor is included.

Keep this as **one PR**: typed pending-value destruction, effect/lifetime implementation, both regressions, and the compatibility note are one correctness unit. Do not split the explicit destruction out as an optional optimization, because it is what exposes the new user-hook call to normal effect checking. Reopening, external channel libraries, new concurrent-close semantics, exception-policy changes, and any type-trait optimization should remain outside this branch.

The parent reviewed production source, ownership obligations, and the initial generated code. An independent native Astra reviewer then checked the final explicit-call shape, source/evidence hashes, effect probe, tests, and changelog. Their final assessment is in [review.md](channel-pending-destruction/review.md). There are no unresolved review blockers in this prepared branch. Upstream review and CI are still required; this local assessment does not claim upstream acceptance.

## Suggested PR title

Destroy pending channel messages on close under ARC/ORC

## Suggested PR description

```markdown
## Problem

Under ARC and ORC, a successful built-in channel send transfers ownership of
its message into the queue. Closing the channel with pending messages frees
the raw buffer without running their destructors, losing cleanup of resources
owned by those messages. A move-only token reproduces the missing destruction
without concurrent channel users.

## Change

Before deinitializing the raw channel, typed `close[TMsg]` drains the live
pending range through `rawRecv` and explicitly destroys each message. This
reuses the existing ring bookkeeping and avoids destroying stale consumed
slots. The refc region path is unchanged.

The temporary uses zero-initialized storage that is fully overwritten by
`rawRecv`, avoiding field-default construction while supporting `requiresInit`
payloads. Explicit destruction in a `nodestroy` routine gives one cleanup per
received value and exposes the destructor call to normal effect checking.

## Compatibility and cost

Pending message destructors now run on the closing thread. The existing
precondition that no threads access or wait on the channel still applies.
The cleanup is linear in pending messages, plus destructor work, including a
linear traversal for trivial message types.

`close` retains its existing `gcsafe` contract. Message types whose destructor
is inferred as GC-unsafe can now be rejected when `close` is instantiated;
the changelog records this consequence. This does not change Nim's general
destructor exception policy or add concurrent-close support.

## Validation

- Baseline `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` fails the
  pending-token destructor assertion under both ARC and ORC.
- New runtime regression passes under ARC and ORC with C and C++, including
  `--warningAsError:UnsafeDefault`. It covers empty/pending/drained queues,
  growth and wrap, move-only values, failed `trySend`, nested managed payloads,
  and required initialization with a nonzero field default.
- A separate compile regression rejects a GC-unsafe payload destructor at
  `close`; its expectation fails on the baseline and passes with this fix.
- Existing `tchannel_mpmc` passes under ORC/refc and `ttryrecv` under refc.
  A focused lifecycle/reopen control passes under ARC/ORC/refc.
- Generated C inspection confirms one receive and one explicit destruction
  per live entry, with no implicit second cleanup. `git diff --check` passes.

These are focused Linux amd64 checks using the same Nim 2.4.1 compiler with
baseline or patched `--lib`; a full suite and compiler bootstrap were not run.
```
