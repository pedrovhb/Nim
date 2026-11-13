# Proposed PR: clarify completeStruct ABI checks

## Branch and scope

| Item | Value |
|---|---|
| Repository | `/bprojs/nim_repo` (`nim-lang/Nim`) |
| Target branch | `devel` |
| Prepared branch | `docs/complete-struct-abi` |
| Worktree | `/bprojs/nim_pr_worktrees/docs-complete-struct-abi` |
| Base | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` |
| Commit | `497b2ef5d4147d0e4d69aefee6fb5274f49723b0` |
| Changed file | `doc/manual.md` — four added lines, two removed |
| Status | Committed locally; worktree clean; not pushed or submitted |

This corrects a factual documentation overstatement. `completeStruct` is the binding author's layout promise. The optional `-d:checkAbi` check compares total sizes; it does not establish that the fields, their offsets, or alignment agree. The change also names the existing known-size requirement and flexible-array exclusion. Compiler behavior is unchanged.

The implementation is directly visible in [`addAbiCheck`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/ccgtypes.nim#L347-L358). The [original investigation](../vm_interop/documentation_contracts.md#nim-doc-abi-001--completestruct-does-not-validate-all-field-layouts) includes a deliberately incorrect same-size binding that the size assertion cannot distinguish. That invalid binding is evidence for the documentation correction, not a proposed regression contract requiring invalid bindings to compile.

## Validation and review

- Existing `tests/misc/msizeof5.nim` compiled successfully with `-d:checkAbi`.
- Its existing `-d:caseBad` mode failed with the expected C size assertions, including `BadImportcType`, `Foo2`, `Foo5` and `Foo6`. This is an expected rejection, not a suite failure.
- `nim md2html` rendered the full edited manual successfully. The changed paragraph was inspected in the generated HTML. The command reported warnings elsewhere at manual lines 3185 and 6 (list indentation and the `nimversion` substitution); neither location was edited.
- An initial `rst2html` command used the wrong parser for this Markdown source. It is retained in the evidence as a setup error, followed by the successful `md2html` command used by `tools/kochdocs.nim`.
- `git diff --check` passed, and the committed worktree is clean.
- The static-inference agent independently checked the wording against `addAbiCheck` and found no blocker. No new tests were added for this prose-only change.

Commands, full outputs and return codes: [validation.json](complete-struct-abi/validation.json). Branch metadata: [branch.json](complete-struct-abi/branch.json).

Live upstream `devel` was still the stated base on 10 November 2026. Focused searches found no open `completeStruct` PR and found the historical ABI implementation PR #13926. These bounded searches do not establish that no other related discussion exists. [Upstream check](complete-struct-abi/upstream.json).

## Suggested PR title

Clarify the scope of completeStruct ABI checks

## Suggested PR description

```markdown
The manual currently says mismatched fields in a `completeStruct` declaration
will cause a static assertion. This overstates the check: `completeStruct`
is the binding author's promise that the Nim declaration matches the C layout.

Document that `-d:checkAbi` enables a total-size assertion when Nim knows the
size and the object has no flexible `UncheckedArray` field. The assertion does
not verify field offsets or alignment. This follows `addAbiCheck` in
`compiler/ccgtypes.nim`; compiler behavior is unchanged.

Validation:

- Existing `tests/misc/msizeof5.nim` compiles with `-d:checkAbi`; its
  `-d:caseBad` mode produces the expected size assertions.
- The edited manual renders with `nim md2html`.
- `git diff --check` passes.
```

## Boundaries

This PR does not add field-offset or alignment verification. Such checks need separate consideration for unions, bitfields, packed or flexible layouts, and C++ types. There is no runtime or compiler compatibility change in this branch. The documentation commit carries the guide's `[skip ci]` convention; upstream submission and CI policy can be revisited when the PR is actually opened.
