# Channel reopening: no new fix proposed

The second code-fix round briefly considered clearing the freed channel buffer pointer in `deinitRawChannel`. Source inspection alone suggested that the `assert c.data == nil` in `initRawChannel` would reject reopening a previously used channel. **The executable evidence contradicts that suspected failure.** No production patch or PR commit was made.

The unchanged library at `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` passes the retained [lifecycle control](repro.nim) under **ARC, ORC and refc**. It covers an unused channel, repeated drained bounded/unbounded channels, closing with pending integer messages, reopening with a different capacity, and normal send/receive/full-queue behavior. [Exact baseline commands and results](baseline.json).

The generated C for `initRawChannel` starts with `zeroMem` and lock/condition initialization; it contains no `Channel already open` assertion. `lib/system.nim` includes the channel implementation within its `checks: off` scope, and the assertion template is conditional on its compilation option. Thus the apparent assertion path in the source is not present in the tested library. The existing reset is sufficient for these reopen cases.

Upstream already addressed reopening in [PR #26230](https://github.com/nim-lang/Nim/pull/26230), following the older [issue #6369](https://github.com/nim-lang/Nim/issues/6369). The [bounded upstream check](upstream.json) records the history and search results. The issue remaining open does not establish that its old reproducer still fails at this revision.

The temporary worktree and branch `fix/channel-reopen-buffer` were removed after verifying that they contained no production edits or commits. The retained control can be rerun against the canonical checkout, for example:

```sh
/bprojs/nim_repo/bin/nim c -r --threads:on --mm:orc \
  --lib:/bprojs/nim_repo/lib \
  /bprojs/nim_repo/pedro_notes/prepared_prs/channel-reopen-buffer/repro.nim
```

This is independent of the confirmed pending-message destruction defect. A channel can reopen successfully while still leaking owned payloads when its previous contents were discarded. No claim is made about concurrent close/reopen, which is outside the existing close precondition.
