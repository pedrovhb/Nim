# Prepared Nim and Nimble PR branches — 10 November 2026

The six Nim changes are integrated into `pedro/devel`.
Their original branch names and worktree paths below are historical.
Use the [exported patches](#commits-and-review-files) to inspect the original diffs.
The Nimble worktree belongs to a separate repository.

## Original preparation

Seven independent PR branches are prepared across two rounds. The latest [Nim implementation round](nim-code-round2.md) adds VM process-argument forwarding and pending-channel-message destruction. The first round supplied the static-inference guards, Nimble offline fix and three documentation corrections. Substantial compiler representation and language-policy work remains deferred.

Each selected change has its own independent branch and worktree. The linked notes contain the proposed title, complete suggested PR description, scope, validation and review evidence. Investigation notes are kept out of the upstream commits.

## Selected PRs

| Proposed PR | Repository / target | Prepared branch | Scope | Preparation status |
|---|---|---|---|---|
| [Forward VM execCmdEx strings](vm-execcmdex-strings.md) | Nim / `devel` | `fix/vm-execcmdex-strings` | One callback expression and a three-mode compiler regression | Committed and validated |
| [Destroy pending channel messages](channel-pending-destruction.md) | Nim / `devel` | `fix/channel-pending-destruction` | Typed ARC/ORC close cleanup, ownership/effect regressions and changelog | Committed and validated |
| [Guard zero divisors in static inference](static-inference-zero.md) | Nim / `devel` | `fix/static-inference-zero-divisor` | Three existing arithmetic conditions; two focused regression files | Committed and validated |
| [Respect offline mode when reading package lists](nimble-offline-registry.md) | Nimble / `master` | `fix/offline-package-list-fetch` | Registry fetch/automatic-bootstrap guards and module regressions | Committed and validated |
| [Correct concept subset specificity](concept-subset-specificity.md) | Nim / `devel` | `docs/concept-subset-specificity` | Two-line manual correction | Committed and validated |
| [Clarify first-match import search](import-search-order.md) | Nim / `devel` | `docs/import-search-order` | Search-order and source-directory wording | Committed and validated |
| [Clarify completeStruct ABI checks](complete-struct-abi.md) | Nim / `devel` | `docs/complete-struct-abi` | Optional size-check contract and its limits | Committed and validated |

The Nim branches each start from `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`, which matched live upstream `devel` when checked. The Nimble branch starts from current upstream `master`, `3907117d3e27a94428c316616629547416b95b53`. Its canonical checkout remains at the earlier investigation baseline; only the new worktree uses the newer base.

## Commits and review files

All seven branches contain exactly one commit over their stated base. Worktree directories below are under `/bprojs/nim_pr_worktrees/`.

| Change | Commit | Worktree directory | Exported patch |
|---|---|---|---|
| VM process arguments | `0b72bbb06d11cb89f147cd9e0d6b477e0bb9c392` | `vm-execcmdex-strings` | [vm-execcmdex-strings.patch](patches/vm-execcmdex-strings.patch) |
| Channel message destruction | `c9c44e3860a8d73051a37b004bacd02b9108aa49` | `channel-pending-destruction` | [channel-pending-destruction.patch](patches/channel-pending-destruction.patch) |
| Static inference guards | `52af97631ff2308944153523a363d14bc0d9f513` | `static-inference-zero` | [static-inference-zero.patch](patches/static-inference-zero.patch) |
| Nimble offline registry | `b999dc5694c548eafae47d2a43b9379285680d76` | `nimble-offline-registry` | [nimble-offline-registry.patch](patches/nimble-offline-registry.patch) |
| Concept specificity | `2bf03a20018dd0ff601683621f95cbe30b063b24` | `docs-concept-specificity` | [concept-subset-specificity.patch](patches/concept-subset-specificity.patch) |
| Import search | `3414be8ae1c4b00bed88f0401152fa77126c4722` | `docs-import-search` | [import-search-order.patch](patches/import-search-order.patch) |
| completeStruct ABI checks | `497b2ef5d4147d0e4d69aefee6fb5274f49723b0` | `docs-complete-struct-abi` | [complete-struct-abi.patch](patches/complete-struct-abi.patch) |

[catalog.json](catalog.json) contains the exact repository, branch, base/head, changed files, proposed title, complete suggested description and patch digest for every entry. These are exported with `git format-patch`; each contains only that PR's committed diff.

## Validation summary

- VM process arguments: all three final modes fail on the baseline and pass with the patch, using identical static/runtime assertions. Defaults, empty strings, paths with spaces, options, exit codes, invalid-directory errors and the existing feature gate are checked. The environment argument remains a separate repair.
- Channel cleanup: ownership tests pass on C/C++ under ARC/ORC, and the direct GC-unsafe-hook compile regression passes. Baseline regressions fail as expected. Existing ORC/refc channel checks and the reopening controls pass. Final generated code confirms one explicit destructor per received message; the effect-checking and initialization decisions are recorded in the [round report](nim-code-round2.md).
- Static inference: all three final regression modes fail on the baseline with `DivByZeroDefect` and pass with the intended inference diagnostic after the guard. Arithmetic controls pass; Testament `statictypes` passes 26/26 and `concepts` passes 56/56.
- Nimble: the fresh-cache all-local offline build changes from one registry GET to zero and still succeeds. The new module regression records two requests before the fix and none afterward. All four packageinfo tests and all four existing offline tests pass with the fix, including the online positive control, local/cached/mixed-list checks and dead-proxy check. The temporary loopback server is stopped.
- Concept documentation: the narrower declaration concept wins the executable control.
- Import documentation: path-order reversal and both source-local import/include controls agree with the wording.
- ABI documentation: existing good/bad size checks behave as expected; the edited manual renders with `md2html`.
- All committed diffs pass whitespace checks and all prepared worktrees are clean. The canonical checkouts have no tracked or staged changes from this round.

Independent reviewers checked the patches and descriptions. The Nimble review caught a test-fixture proxy dependency; the channel review caught missing effect checking for implicit destruction. Both were corrected and verified before the respective final commits. Reviews are recorded in the [first-round audit](audit.md) and [second-round audit](nim-code-round2-audit.md); cumulative structural evidence is in [integration-check.json](integration-check.json).

## Why these qualify

**VM process arguments:** forwarding the two omitted string slots restores the native routine's existing working-directory and stdin behavior. The same callback, options, result conversion and gate are used; environment-table bridging is explicitly outside this PR.

**Channel cleanup:** ARC/ORC send transfers ownership into the channel, so closing must destroy pending owned values before freeing the buffer. The typed close routine already has the required message type. The repair uses the existing raw receive path, with explicit destruction and focused controls for ownership, initialization and the normal hook effect boundary. The closing-thread behavior, linear pending-count cost and compatibility implication are documented.

**Static inference:** an inverse arithmetic step must not execute remainder or division with a zero divisor. Short-circuiting those three operations falls through to the existing “cannot infer” diagnostic. It does not choose an arbitrary parameter value or redefine successful inference. The regression controls preserve explicit parameters, ordinary multiplication/division, nondivisible rejection and the current choice for lossy integer division.

**Nimble offline mode:** an offline registry read must not make an HTTP request. The automatic bootstrap skips remote lists and still permits local-file lists; the fetch routine rejects a remote download before networking. Cached indexes and all-local builds remain usable. The patch does not change the resolver, dependency path ownership or parser selection.

**Documentation:** each statement contradicted the implementation or its own surrounding example. These branches state the behavior already demonstrated by the investigation and focused controls. They introduce no compiler or runtime behavior change.

## Submission order and review boundary

The suggested implementation sequence is the static guard, VM string forwarding, then channel cleanup. Nimble is independent and belongs in the Nimble repository. The three documentation changes can be proposed independently; each has one subject and one changed documentation file. No branch depends on another prepared branch.

The descriptions identify what was actually run. Compiler validation uses a direct build and affected Testament categories; it is not a full bootstrap or cross-platform CI claim. Documentation branches use source checks and small behavioral controls. The completeStruct branch also renders the edited manual. The documentation commits use the checked-in contribution guide's `[skip ci]` convention; revisit CI choices when submitting.

## Deferred from this batch

| Candidate | Reason to defer |
|---|---|
| Concept layout-cache isolation, associated-type representation, scoped callee binding and named constraints | Substantial compiler state, representation or phase-order work |
| Static range enforcement and argument canonicalization | Wider matching/compatibility scope; existing upstream issues |
| Managed-global destruction and foreign-cstring support | Ownership, lifetime and aliasing correctness need separate work |
| Timeout observer preservation/cleanup | Prior compatibility disagreement plus retention requirements |
| Declaration modes/effects, witnesses, refinement and shared binding | Contract or language-policy questions remain |
| UTF-8 validation | Existing upstream PR #26650 already covers the core defect |
| Nimble local-root provenance and owner-relative file paths | Resolver context propagation requires a separate effort |
| patchFile anchors and ignored parser selector | Documentation versus compatibility policy needs a deliberate choice |
| Compile-time VM restriction prose and other VM API repairs | Kept out to bound this first batch; some wording/API corrections need a broader supported-operation contract |
| String callback GC-safety | The [two-hook annotation attempt](comment-hook-gcsafe.md) exposed another effect chain through the recursive lazy loader; no partial PR is proposed |
| VM execCmdEx environment argument | Requires a separate StringTableRef conversion bridge; the prepared PR repairs only workingDir/input |

A separate [channel-reopening suspicion](channel-reopen-buffer/assessment.md) was disproved on the current baseline and was not turned into a PR.

See the [original division plan](../PR_PLAN.md) and [upstream contribution guidance](../upstream/CONTRIBUTING.md) for the remaining candidates.

## Workspace locations

- Canonical Nim checkout and this index: `/bprojs/nim_repo`.
- Canonical Nimble checkout: `/bprojs/nim_agent_guides/resources/nimble`.
- Prepared worktrees: `/bprojs/nim_pr_worktrees/`; exact paths are recorded in each PR note.

These are local preparations. No branch has been pushed and no GitHub issue, comment or pull request has been submitted.
