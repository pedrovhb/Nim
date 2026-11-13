# Independent review: pending built-in channel destruction

Reviewed on 2026-11-10 by the independent channel reviewer.

## Disposition and reviewed scope

**No remaining blocker for the reviewed implementation.** The patch repairs a
demonstrated ownership loss with a small change to typed `Channel.close`, two
focused regression tests, and the corresponding compatibility changelog entry.
It is suitable as one independent PR.

- Branch: `fix/channel-pending-destruction`.
- Worktree: `/bprojs/nim_pr_worktrees/channel-pending-destruction`.
- Base: `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`.
- Final reviewed commit: `c9c44e3860a8d73051a37b004bacd02b9108aa49`.
  Its source and tests are identical to the tested implementation; the final
  amendment adds only the reviewed compatibility changelog bullet.
- Production change: `lib/system/channels_builtin.nim`.
- Tests: `tests/parallel/tchannelclose.nim` and
  `tests/parallel/tchannelcloseeffects.nim`.

This review inspected the source, generated C, and the owner's recorded
baseline/final commands and results. It did not rerun a broad suite or change
implementation files. The final evidence and the inspected files have matching
SHA-256 values:

| File | SHA-256 |
| --- | --- |
| `lib/system/channels_builtin.nim` | `62aca02f72aa10fcd0441cc55b9af22ce5bee84fa716145dabafa53114ef571f` |
| `tests/parallel/tchannelclose.nim` | `4cf9c5d13d35dbffd3a3e8f67ac1011e8c0157efcf33f04d6938625ecf665a18` |
| `tests/parallel/tchannelcloseeffects.nim` | `500a40cb761d683a478372bfc902278474325a095bf9efc35aa5e5bc551b0eb4` |

## Ownership and cleanup correctness

The original [ownership investigation](../../runtime_generics/channel-ownership.md)
and [baseline evidence](baseline.json) establish the defect under both ARC and
ORC. Successful sink-send transfers ownership into the byte ring and marks the
sender moved. The original close frees the shared allocation without visiting
pending typed values. The deterministic regression fails at the pending-message
destruction assertion on the unchanged library. It does not depend on thread
scheduling.

The final cleanup loop is in the typed close, where `TMsg` remains available.
It repeatedly receives one live item into fresh typed storage and explicitly
destroys that item before receiving the next one. Only then does it call the
original raw deinitialization.

The implementation preserves the important ring and ownership invariants:

- `c.count` is the number of live entries, and `rawRecv` advances the head using
  the existing mask. It does not scan capacity or destroy stale, already-received
  slots. The original capacity is still available during the loop.
- `rawRecv` moves the stored representation into a properly aligned local
  `TMsg`. The cleanup does not invoke a copy hook. A payload with a forbidden
  `=copy` is part of the passing regression.
- Each item receives exactly one explicit destructor invocation during normal
  cleanup. The `nodestroy` pragma prevents an additional implicit cleanup of
  the same temporary. No `wasMoved` hook is newly called during close.
- Empty and drained queues skip the loop. Bounded-queue failure continues to
  leave ownership with the sender. The test distinguishes that failed-send
  destruction from the accepted item subsequently destroyed by close.
- Generated destruction handles the tested ref/sequence/string payload, including
  its nested move-only tokens.

[Final generated C](codegen.json) contains six extracted close instantiations:
token, nested managed payload, and required-initialization payload under both
ARC and ORC. Each has one `rawRecv`, followed by one destructor inside the live
entry loop, and raw deinitialization after the loop. There is no implicit second
destruction or moved hook in these bodies.

## Temporary initialization and the warning scope

A normal `default(TMsg)` is unsuitable for raw receive because object field
defaults can create a value that would then be overwritten. A `noinit` variable
was also unsuitable: the required-initialization payload was rejected.

The final `zeroDefault(TMsg)` creates only temporary storage before the full
raw receive. The narrowly scoped `warning[UnsafeDefault]: off` applies to that
initialization alone and is immediately popped. It does not suppress effect
checking or arbitrary warnings.

For required-initialization types the zero representation need not be a valid
message. The relevant safety argument is the absence of a value use before the
overwrite:

1. `typeInfo(msg)` is the only apparent intervening use.
2. `genGetTypeInfo` in `compiler/ccgexprs.nim` uses the argument node's type to
   emit a static type descriptor; it does not evaluate the message.
3. The generated C passes an `NTI...` descriptor and the local address to
   `rawRecv`, which copies the entire stored representation before destruction.

The regression passes under C and C++ with
`--warningAsError:UnsafeDefault` for both ARC and ORC. The required-initialization
case includes a nonzero scalar field default. Generated code confirms that the
cleanup does not evaluate field defaults.

## Effect review and the change made during review

The first candidate relied on an implicitly inserted scoped destructor. A full,
reachable `nim c --compileOnly` probe accepted a message destructor that accessed
a GC-managed global, even though `close` is under the module's `gcsafe`
declaration. Matching baseline acceptance was not sufficient evidence: baseline
close never called that destructor.

The final patch uses `close {.nodestroy.}` with an explicit `=destroy(msg)`
call. This subjects the hook invocation to normal call effect checking without
a forced safety cast. The direct GC-global destructor probe is now rejected
because close calls a GC-unsafe destructor. The regression expresses that
specific rejection with `not compiles`; it fails on the original library and
passes on the final library under ARC and ORC.

Evidence is retained in
[the full implicit compile probe](effect-compile.json),
[the explicit nodestroy probe](effect-explicit-nodestroy.json), and
[the final regression results](validation-final.json).
The explicit destroy-plus-wasMoved trial is retained separately; the final shape
avoids introducing that additional user hook.

This has a real compatibility consequence: a direct GC-unsafe payload destructor
that the old close accepted can now be rejected when close is instantiated. The
existing `gcsafe` and `raises: []` declarations are retained, but the function
now calls destruction and therefore has a hook whose effects must be checked.
The reviewed changelog entry accurately states this consequence and the
closing-thread behavior.

This review does **not** establish that Nim's compiler can prove safety for
every nested or custom destructor. Broader hook/effect propagation limitations
are outside this stdlib repair. Likewise, the raising-destructor probe produces
the existing Effect warning; `doc/destructors.md` calls raising destructor
behavior implementation-defined. There is no new guarantee that raw
deinitialization completes after a destructor raises. No throwing destructor
was executed in these probes.

Destructors execute on the closing thread. The existing requirement that no
thread be accessing or waiting on the channel when close is called remains
essential. This change does not add a concurrent-close protocol.

## Validation assessed

[validation-final.json](validation-final.json) records the commands, results,
and matching final source hashes. Development experiments remain in separate
records and should not be described as final failures.

| Check | Recorded result |
| --- | --- |
| Original library, pending-message regression, ARC and ORC | Expected runtime assertion failures |
| Original library, direct unsafe-hook rejection regression, ARC and ORC | Expected compile-time assertion failures because the old close accepted it |
| Final pending-message regression, C and C++, ARC and ORC | All pass with UnsafeDefault treated as error |
| Final direct unsafe-hook rejection regression, ARC and ORC | Both pass |
| Existing `tchannel_mpmc.nim`, ORC and refc | Both pass |
| Existing `ttryrecv.nim`, refc | Pass |
| Retained close/reopen lifecycle control, ARC, ORC, refc | All pass |
| Generated C, three payload forms in ARC and ORC | One explicit destruction per live item, before raw deinit |

The runtime regression covers empty, pending, grown, wrapped, grown-after-wrap,
drained, and failed-trySend cases, as well as nested managed payloads and a
required-initialization object. Per-ID counts check both missing destruction and
double destruction.

These are focused Linux checks using the available compiler. They are not a
full bootstrap, a complete test-suite run, or cross-platform execution evidence.
C++ was compiled and executed; the extracted code-generation review is of C.

## Blast radius and PR boundaries

The production change is confined to generic builtin-channel close under
`gcDestructors`. The non-destructor/refc region deallocation body remains
unchanged. The added `nodestroy` pragma has no owned temporary to change in that
branch, and the refc controls pass.

The meaningful behavioral change is that pending payload destructors now run.
Programs can observe their side effects and the associated effect checks.
That is the necessary ownership completion. The module's recommendation of the
external threading package should be acknowledged if maintainers ask about
support policy, but the builtin implementation has an explicit ARC/ORC
ownership path and a close resource contract.

Keep this as one PR containing the production fix, both regressions, and its
compatibility note. Reopening, queue concurrency policy, external
threading-package behavior, and compiler-wide effect inference belong outside
it. In particular, the separate
[reopening assessment](../channel-reopen-buffer/assessment.md) disproved a
current reopening defect on this baseline; no additional reopening patch is
warranted.

The implementation is small enough for this round's requested scope. Its
correctness requires the ownership and effect reasoning above, which should
remain visible in the accompanying notes and proposed description.

