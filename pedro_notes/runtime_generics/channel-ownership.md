# NIM-CHANNEL-001: pending built-in channel elements lose destruction

## Result and scope

Confirmed on the guide baseline and requested checkout under **both ARC and
ORC**. Closing a channel with pending move-only values invokes none of their
destructors. Draining the same values before closing destroys them normally.
The reproducer has no concurrent users and satisfies `close`'s documented
precondition. It does not establish a defect in the separate
`nim-lang/threading` implementation or in the legacy refc deep-copy path.

The original repro was rerun unchanged. The expanded
[`repros/channel_ownership.nim`](repros/channel_ownership.nim) uses a non-copyable
token, counts destructions and records IDs in an integer bit mask:

| Case | Actual destructions | Expected ownership end |
| --- | ---: | ---: |
| Empty queue | 0 | 0 |
| One pending token | 0 | 1 |
| Seven pending tokens after queue growth | 0 | 7 |
| Four-element buffer, receive two, send two to wrap, close | 2 | 6 |
| Explicitly receive one token, then close | 1 | 1 |
| Bounded queue: failed `trySend`, then receive accepted token | 2 | 2 |

The wrap case's mask contains only the two explicitly received IDs. This
distinguishes live queue entries from stale bytes in already-received slots.
The failed-`trySend` control confirms ownership remains at the sender on failure.
These are destructor observations; the probe does not estimate leaked byte counts.

Run the common command from [README](README.md) with
`repros/channel_ownership.nim`; repeat with `--mm:arc`.

## Causal source trace

At `a6e1c7df`, the relevant file is
[`lib/system/channels_builtin.nim`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/lib/system/channels_builtin.nim):

1. The destructor-mode generic `send` takes `sink TMsg`. After `sendImpl` succeeds,
   it calls `wasMoved(msg)`. Destruction by the original sender is deliberately
   disabled because ownership has moved into the channel.
2. `rawSend` stores raw bytes in the circular buffer. `rawRecv` copies those
   bytes into the destination and advances `head`; it does not clear old slots.
3. `close[TMsg]` delegates directly to non-generic `deinitRawChannel`.
4. Under destructor-based memory management, `deinitRawChannel` releases the
   raw shared allocation. It never visits pending `TMsg` objects or calls their
   generated/user destructors. Under non-destructor management a separate
   region-allocation path exists.

The ownership break is complete before any question about multiple threads:
the sole owner is discarded as untyped memory. The relevant implementation is
byte-identical to the guide baseline. The module introduction recommends
`nim-lang/threading` for ARC/ORC, but the built-in implementation still has an
explicit ARC/ORC send path and `close` promises to free associated resources.
That recommendation should inform maintainer scope, not hide the observed loss.

## Fix considerations

**Likely scope:** a focused change at typed `close[TMsg]`, or a typed cleanup
operation passed into its raw helper, plus tests. The generic close already knows
`TMsg`; a global redesign of runtime type metadata is not obviously necessary.
Whether the library intends to support this use or formally require a drained
queue should be confirmed with maintainers. Requiring drainage would be an API
contract decision, not a mechanical explanation for current behavior.

Correctness traps for an eventual implementation:

- Destroy exactly `tail - head` live entries using circular-buffer masking.
  Destroying all capacity slots would double-destroy previously received values
  and touch uninitialized entries. Growth and wrap are distinct cases.
- Avoid introducing a copy of a move-only message. If cleanup drains through a
  temporary, every iteration must end that temporary's ownership before the next
  raw overwrite; reusing an initialized temporary carelessly repeats the leak.
- `deinitRawChannel` currently marks `cap` dead before freeing storage. A cleanup
  loop requiring the original mask/capacity must run before that state change or
  retain the necessary metadata.
- User destructors run on the closing thread. Review the module's `raises: []`
  and `gcsafe` environment and preserve its existing no-concurrent-users contract.
  Do not add blocking receives or a new concurrent-close protocol in this fix.
- Keep the refc region path distinct. It has deep-copy/region semantics rather
  than the ARC/ORC transferred-payload ownership demonstrated here.
- Preserve empty queues, bounded queues, moved-from senders and failed
  `trySend` behavior. Avoid changing reopening or unrelated queue state handling
  while addressing element destruction.

**Blast radius:** localized runtime code, but potentially severe mistakes because
incorrect cleanup produces double destruction rather than a diagnostic. The
regression must use a destructor with visible effects, a move-only payload and a
wrapped queue; a plain integer/string smoke test alone cannot establish ownership
correctness. ARC and ORC are both required. A refc smoke test is useful to prove
the separate branch remains intact, but refc was not executed in this round.

## Suggested PR

One PR for pending-element destruction and corresponding ARC/ORC tests, likely
beside existing channel tests under `tests/parallel/` or destructor regressions
under `tests/arc/`. Include the sequential minimal example in the issue/PR body;
the defect does not require a scheduler-dependent reproduction. Keep changes to
channel API design or the external threading package out of this PR.
