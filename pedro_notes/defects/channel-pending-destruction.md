# Destroy pending ARC/ORC channel messages when closing

## Symptom and cause

Closing a channel with pending messages frees its queue storage without
destroying the values still owned by that queue. Under ARC/ORC this loses
managed payloads and skips user destructors. Already received values belong
to their receivers and must not be destroyed again.

The fix makes typed `close[TMsg]` drain the live ring entries through the
existing `rawRecv` operation before releasing the backing queue. A zeroed
temporary is fully overwritten by each received representation, then explicitly
destroyed. The narrowly scoped `nodestroy` implementation prevents a second
implicit cleanup; the explicit destructor call retains normal effect checking.

Closing still requires no concurrent channel users. Destructors run on the
closing thread, and close now traverses every pending message, including
trivially destructible ones. A message destructor incompatible with `gcsafe`
can now make the close instantiation fail; the original change records that
compatibility consequence in `changelog.md`.

## Original change and reproduction

Original commit: `c9c44e3860a8d73051a37b004bacd02b9108aa49` on
`fix/channel-pending-destruction`, based on
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. It changes
`lib/system/channels_builtin.nim`, adds the changelog entry and adds:

- `tests/parallel/tchannelclose.nim`: compile/run with `--threads:on` under
  `--mm:arc` and `--mm:orc`, for C and C++, with
  `--warningAsError:UnsafeDefault`.
- `tests/parallel/tchannelcloseeffects.nim`: compile under ARC/ORC; its
  `not compiles` assertion checks that a GC-unsafe destructor is rejected.

Ownership cases cover empty queues, growth, ring wraparound, growth after
wraparound, consumed slots, move-only values, failed sends, managed nesting
and a message type with a required field initialization/default.

## Validation record

Historical validation on **2026-11-10**: baseline ownership assertions failed;
the patched library passed C/C++ × ARC/ORC and the effect controls. Existing
MPMC channel tests passed with ORC/refc, `ttryrecv` passed with refc, and reopen
controls passed with ARC/ORC/refc. Generated C showed one destructor call per
live queue entry. These tests used the same Nim 2.4.1 compiler with explicit
baseline/patched `--lib` paths; no compiler bootstrap was claimed.

Fresh validation on **2026-11-13**, using the pristine `b27dcb4f7` Nim 2.4.2
compiler: the upstream library failed the ownership and effect regressions
under both ARC and ORC (four expected baseline failures). The integrated
library then passed ownership under C/C++ × ARC/ORC, the two effect checks,
MPMC under ORC/refc, and `ttryrecv` under refc: **9/9 current checks** matched
their expected outcomes. Explicit `--lib` paths selected the library under
test; the compiler executable was the same in both comparisons.

## Evidence

- [Original change and limitations](../prepared_prs/channel-pending-destruction.md)
- [Exact historic validation](../prepared_prs/channel-pending-destruction/validation-final.json)
- [Generated-code check](../prepared_prs/channel-pending-destruction/codegen.json)
- [Independent ownership/effect review](../prepared_prs/channel-pending-destruction/review.md)
- [Fresh upstream failures](../validation/2026-11-13/prepared-fixes-upstream.json)
- [Fresh integrated-library checks](../validation/2026-11-13/prepared-fixes-current.json)
