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
