# Proposed PR: correct concept subset specificity

**Status:** prepared and committed locally; no upstream PR or push.

| Item | Value |
|---|---|
| Repository | `/bprojs/nim_repo` (`nim-lang/Nim`) |
| Branch | `docs/concept-subset-specificity` |
| Worktree | `/bprojs/nim_pr_worktrees/docs-concept-specificity` |
| Base | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` (`devel`) |
| Commit | `2bf03a20018dd0ff601683621f95cbe30b063b24` |
| Changed file | `doc/manual.md` |
| Diff size | 2 insertions, 2 deletions |
| Suggested target | `devel` |
| Suggested PR title | **docs: correct concept subset specificity** |

## Why this is a small, clear correction

The paragraph defines `C1` as accepting a strict subset of the implementations accepted by `C2`, then says overload resolution prefers `C2` because it is more specific. The accepted-set definition makes `C1` narrower. The patch names `C1` as the preferred concept and removes the ambiguous phrase “will match to”. It changes no compiler behavior or surrounding complexity-based tie-breaking explanation.

The existing declaration-concept probe chooses `SizedReadable` (requirements `read` and `len`) over `Readable` (requirement `read`). This is separate from the unresolved expression-concept refinement problem described in the [investigation](../concepts/semantics-and-docs.md).

Source reviewed: [`compiler/concepts.nim::conceptsMatch`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/concepts.nim) and [`compiler/sigmatch.nim::typeRel`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/sigmatch.nim). The latter explicitly describes a strict accepted-type subset as more specific.

## Validation and review

- Re-ran [the existing subset probe](../concepts/repros/subset_order.nim) using `/bprojs/nim_repo/bin/nim` and the matching current library at the base revision: exit 0, output `SizedReadable`.
- `git diff --check` and staged diff check passed; branch worktree is clean after the commit.
- Coordinator independently reviewed the patch and confirmed the scope and direction; no blockers.
- This is a prose-only correction with existing Markdown syntax. No new upstream test, full suite, or documentation render was necessary; no such run is claimed.

Exact commands/results: [validation.json](concept-subset-specificity/validation.json). Branch metadata: [branch.json](concept-subset-specificity/branch.json).

## Upstream overlap check

On 2026-11-10, the live `devel` commit matched the base above and the raw upstream manual still contained the reversed sentence. A bounded open-PR search for `subset concept` found no results. This is an overlap check, not proof that no related discussion exists. [Recorded sources and results](concept-subset-specificity/upstream.json).

The local commit title includes `[skip ci]`, following the checked-in contribution guide's suggestion for documentation-only changes. The proposed PR title below omits that execution hint.

## Suggested PR description

```markdown
The “Concept subset matching” section defines `C1` as accepting a strict subset of the implementations accepted by `C2`, but the next sentence says overload resolution prefers `C2` as the more specific concept.

Correct the preferred concept to `C1` and remove the ambiguous match-direction wording. This agrees with the existing declaration-concept matcher and leaves compiler behavior unchanged.

Validation:

- A declaration-concept example with `Readable` (`read`) and `SizedReadable` (`read` plus `len`) selects the `SizedReadable` overload on devel (`a6e1c7df`).
- Checked the subset relation in `conceptsMatch` and the specificity explanation in `typeRel`.
- `git diff --check` passes.
```
