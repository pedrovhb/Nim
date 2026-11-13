# Second preparation round: Nim implementation fixes

This round follows the request for more Nim fixes with no documentation-only PRs. It retains the preference for small corrections with concrete correctness criteria and leaves broad compiler representation, inference-policy and ownership redesigns outside the batch.

## Selected work

| Change | Branch | Status | PR description and evidence |
|---|---|---|---|
| Honor VM execCmdEx workingDir/input strings | `fix/vm-execcmdex-strings` | Committed as `0b72bbb06d11cb89f147cd9e0d6b477e0bb9c392` | [VM process arguments](vm-execcmdex-strings.md) |
| Destroy pending ARC/ORC channel messages on close | `fix/channel-pending-destruction` | Committed as `c9c44e3860a8d73051a37b004bacd02b9108aa49` | [Channel ownership](channel-pending-destruction.md) |

Both are independent branches of `/bprojs/nim_repo` at `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Live upstream `devel` still matched that base when checked. Worktrees are under `/bprojs/nim_pr_worktrees/`.

## VM process arguments

The VM callback previously forwarded only command/options and ignored the supplied working directory and input. One native call expression now forwards the two string slots. Existing result conversion, process options and the `vmopsDanger` gate remain intact.

The three-mode regression uses a portable native helper and identical compile-time/runtime assertions. Input, cwd and combined cases fail on the baseline and pass after the patch. Default/empty arguments, paths with spaces, explicit options and exit code 7 are covered. The existing VM-danger test passes; disabled-feature rejection and native invalid-directory errors are also checked.

**Remaining boundary:** environment-table conversion is not part of this PR. This is a partial repair of two omitted arguments, so its description does not claim complete VM/native parity or close a report covering all three omitted arguments. [Full PR proposal](vm-execcmdex-strings.md).

## Channel pending-message destruction

The existing ARC/ORC send path transfers ownership into the channel. Closing a channel currently frees its raw storage without ending the lifetime of pending messages. Cleanup belongs at typed `close`, which knows the message type and can destroy exactly the live elements under the existing no-concurrent-users precondition.

The focused regression covers move-only payloads, growth, wrapped queues, consumed stale slots, failed sends, nested managed payloads and required initialization. The implementation receives into a zeroed temporary, then explicitly invokes its destructor. `close` uses `nodestroy` so the compiler does not insert a second cleanup. The temporary does not evaluate field defaults; generated code confirms its type descriptor is static and the full payload is written before destruction.

Independent review found that implicit destruction did not expose the tested GC-unsafe hook to ordinary effect checking, even during full compilation. Explicit destruction resolves that local problem, and a separate compile regression checks rejection of the direct GC-global hook. A narrowly scoped `UnsafeDefault` warning suppression is limited to construction of the temporary that `rawRecv` fully overwrites. It does not suppress GC-safety or exception diagnostics.

The final ownership regression passes on C and C++ under ARC and ORC, with `UnsafeDefault` treated as an error. The effect regression passes under ARC/ORC. Both kinds of regression fail against the baseline as expected. Existing MPMC tests under ORC/refc, refc try-receive checks, and the ARC/ORC/refc reopening control pass.

**Compatibility and cost:** destruction runs on the closing thread under the existing no-concurrent-users precondition. Cleanup is linear in the number of pending messages, including trivial message types in this minimal implementation. Ordinary hook checking can now reject previously accepted GC-unsafe destructors; the PR includes the contribution guide's required changelog note. This does not establish arbitrary destructor thread safety or repair broader compiler effect limitations. [Full PR proposal](channel-pending-destruction.md).

## Candidates not proposed as PRs

**Comment-hook GC-safety:** two hook annotations remove the first diagnostic but do not make the public string callback compile. They expose another effect chain through the recursive lazy loader. The small attempted repair is retained as evidence, with its unexecuted draft tests explicitly marked. No partial annotation PR is proposed; the temporary branch/worktree were removed. [Deferred assessment](comment-hook-gcsafe.md).

**Channel reopening:** a source-level suspicion was disproved by the current baseline. The lifecycle control passes under ARC, ORC and refc, and generated C contains the existing reset without the suspected assertion. Its temporary branch/worktree were removed; no cleanup patch was manufactured for a passing case. [Assessment and control](channel-reopen-buffer/assessment.md).

## Delivery

Each prepared PR has a full suggested title/body in its linked note. The cumulative [index](README.md), [catalog](catalog.json), and patch exports include the prepared commits after final integration. These are local branches; no push, issue, comment or PR submission is part of this round.

Independent review of this two-PR round is recorded in [nim-code-round2-audit.md](nim-code-round2-audit.md). The cumulative [integration check](integration-check.json) verifies branches, exported patches, descriptions, evidence and local links. The first round's [catalog](round1-catalog.json), [integration check](round1-integration-check.json) and [audit](audit.md) remain available as historical records.
