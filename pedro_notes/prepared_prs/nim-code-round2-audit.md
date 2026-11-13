# Second code-fix round: independent scope audit

Audited on 2026-11-10. **Two implementation PRs are prepared; no additional
candidate from this round is presented as ready.** This audit inspected branch
state, production diffs, recorded validation and review notes. It did not rerun
tests.

## Prepared branches

Both branches are one commit directly above
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. They are independent, so either can
be reviewed and submitted without taking the other.

| Proposed change | Branch | Reviewed head |
| --- | --- | --- |
| Honor VM execCmdEx workingDir and input | `fix/vm-execcmdex-strings` | `0b72bbb06d11cb89f147cd9e0d6b477e0bb9c392` |
| Destroy pending builtin-channel messages on close | `fix/channel-pending-destruction` | `c9c44e3860a8d73051a37b004bacd02b9108aa49` |

Both worktrees are clean, and `git diff --check BASE..HEAD` passes for each.
Their source/test identities are recorded in
[VM metadata](vm-execcmdex-strings/metadata.json) and
[channel commit metadata](channel-pending-destruction/commit.json).

### VM argument forwarding

The committed scope is exactly `compiler/vmops.nim` and
`tests/compiler/tvmexeccmdex.nim`. The production diff forwards the two existing
string parameters, in VM argument slots 3 and 4, to the existing native
`osproc.execCmdEx` call. This is a small adapter correction rather than a new VM
process subsystem.

The recorded three-mode regression makes stdin, working-directory, and combined
behavior observable in both static and native execution. All three modes fail
on the baseline and pass with the patched compiler, directly and through
Testament. Existing danger-gated operations, rejection without the feature
flag, and invalid-directory propagation are covered by focused controls.

The environment argument in slot 2 remains unsupported. The PR must not claim
complete execCmdEx parity or resolve that separate representation problem.
Execution evidence is Linux-only; no full bootstrap, complete suite, or
cross-platform run is claimed. See the
[proposed PR note](vm-execcmdex-strings.md) and
[independent review](vm-execcmdex-strings/review.md).

### Pending channel destruction

The committed scope is exactly `lib/system/channels_builtin.nim`,
`tests/parallel/tchannelclose.nim`,
`tests/parallel/tchannelcloseeffects.nim`, and a five-line entry in
`changelog.md`. The changelog accompanies the implementation's compatibility
consequence; this is not a documentation-only PR.

The production change drains exactly the live ARC/ORC entries through the
existing raw receive operation before releasing storage. A typed, zeroed
temporary avoids executing field defaults. Explicit destruction under
`nodestroy` prevents duplicate cleanup and invokes normal hook effect checking.
The warning suppression is limited to the temporary's UnsafeDefault warning.
There is no GC-safety cast or compiler effect-analysis change.

The positive regression checks move-only payloads, exact per-ID destruction,
growth, wrap, growth after wrap, fully drained and failed-send cases, nested
managed values, and required initialization. The final C/C++ ARC/ORC matrix
passes with UnsafeDefault treated as error; existing ORC/refc tests and the
retained lifecycle controls pass. Final generated C confirms one destruction
per live entry for the reviewed payload forms.

The new direct GC-global-hook rejection test records a genuine compatibility
change. Normal effect checking rejects that destructor when close is
instantiated; the patch does not establish universal safety of arbitrary nested
or custom destructors. Raising-destructor behavior remains implementation-defined.
Destruction runs on the closing thread, and the existing no-concurrent-users
precondition remains. See the [independent channel review](channel-pending-destruction/review.md).

The final channel commit differs from the tested implementation commit only by
the reviewed compatibility changelog entry. Source/test hashes match
[validation-final.json](channel-pending-destruction/validation-final.json) and
[codegen.json](channel-pending-destruction/codegen.json); a prose-only amendment
did not require another execution cycle.

## Candidates correctly excluded

- **Comment-hook GC safety:** the small hook-type annotation attempt still
  rejected the original public callback through another lazy-loader effect
  chain. Finishing it requires a broader investigation than this round allows.
  There is no prepared PR or commit. The removed temporary branch/worktree
  leaves its [assessment and evidence](comment-hook-gcsafe.md), with unexecuted
  draft tests explicitly identified.
- **Channel reopening:** the retained lifecycle reproducer passes on the
  unchanged library under ARC, ORC and refc. Inspection of generated code
  disproved the suspected active assertion path. There is no current reproduced
  bug or proposed PR; the temporary branch/worktree was removed. The
  [assessment](channel-reopen-buffer/assessment.md) keeps this separate from the
  confirmed pending-payload ownership loss.

The audit independently verified that neither excluded candidate's temporary
branch remains.

## Canonical checkout and limits

`/bprojs/nim_repo` remains on `devel` at the original base
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Its tracked worktree and index are
unchanged; `pedro_notes/` remains the sole untracked top-level item reported by
Git. The two new changes reside in their authorized worktrees. Earlier prepared
branches were not re-reviewed in this audit.

The coordinator handles the cumulative catalog, exported patches, and final
link/hash packaging. This audit supports the two stated code scopes and their
recorded evidence; it does not broaden the testing or upstream novelty claims.

