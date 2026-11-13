# Contributing upstream: expectations and review evidence

Reviewed 2026-11-10 against Nim `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`, the live upstream contribution page, issue forms, and public PR discussions. Nothing was posted upstream.

## Practical recommendation for this batch

Prepare a sequence of small, source-grounded contributions. Start with clear documentation corrections or a tightly bounded compiler failure. Treat changes to accepted type programs and runtime callback behavior as compatibility decisions, even when the existing behavior is surprising. Use the existing UTF-8 PR and static-argument reports rather than opening duplicates; see [overlaps.md](overlaps.md).

The most useful material to bring upstream is the reduced input, current compiler revision, expected versus observed behavior, a causal explanation, and a focused regression. Our investigation notes are supporting material; a PR should not require reviewers to read the entire investigation directory.

## Written upstream rules

The authoritative checked-in source is [doc/contributing.md](../../doc/contributing.md); its [published version](https://nim-lang.github.io/Nim/contributing.html) was also checked. The repository [readme](../../readme.md) and [bug report form](../../.github/ISSUE_TEMPLATE/bug_report.yml) add practical submission details.

- Target **`devel`**, keep the branch rebased, and provide a descriptive title. An issue number alone does not explain the change.
- Put `fixes #…` or `refs #…` in the **PR body**, not just the title. Use `fixes` only when the issue is actually resolved; partial support should be described as a reference.
- Keep every changed line relevant to the stated purpose. Formatting or automated cleanup belongs in separate commits; avoid sweeping cleanup while fixing an unrelated defect.
- Upstream requires review and green CI; the written approval rule is two core developers or Araq. This describes upstream's rule, not an instruction for us to request or assign reviewers automatically.
- Compatibility-affecting changes and features need a changelog entry. Runtime behavior changes receive especially strong scrutiny; the guide recommends additive or opt-in migration when appropriate.
- Use `git diff --check`. New public procedures need documentation, and runnable examples are encouraged where they explain actual API behavior.
- The readme permits running affected test categories locally when a full suite is impractical; CI remains the acceptance gate. Avoid claiming “all tests passed” when only focused cases were executed.

Some prose is historically stale: the backport section still calls **1.4.x** the current stable branch. Preserve the useful principle—small important fixes can be backported—but confirm the supported target with maintainers instead of copying that literal branch recommendation. The document's examples involving previous CI providers are likewise not a reason to assume those providers are still authoritative.

## Tests and commands that fit this repository

For compiler tests, use `tests/<category>/t*.nim`, with `m*.nim` for import-only support modules. Testament's leading specification block records expected compilation/run behavior, including `errormsg`, exit code, output, relevant targets and flags. Read `testament/specs.nim` and an adjacent test rather than inventing a private convention.

For stdlib tests, extend the corresponding file such as `tests/stdlib/tunicode.nim` where reasonable. Upstream asks for independent `block:` scopes and `doAssert`, and specifically discourages `unittest.suite`/`unittest.test` in these Nim core tests. Prefer an assertion tied directly to the invariant over “finished” output. Documentation `runnableExamples` normally use `assert`, with the documented exception when assertions are disabled in their command.

Examples of the documented runner interface are:

```sh
./koch test run tests/stdlib/tunicode.nim
./koch test run tuples/ttuples_issues
./koch tests
./koch tests --failing all
```

A future fix needs failing-before/passing-after coverage. Our investigation intentionally contains probes that exit 1 and diagnostic macros that deliberately emit errors; those logs are evidence, not an upstream passing suite. Convert only the useful reductions into Testament-style tests when implementing. Keep baseline failure behavior separate from the desired post-fix expectation.

For this batch, the natural targets include concept/type-class tests, `tests/statictypes/`, async tests, stdlib Unicode tests, and compiler-API/VM tests. Preserve memory-manager and feature prerequisites explicitly. Optional libffi cases must not make an otherwise ordinary Nim build assume a local native library exists. Nimble has its own test runner and conventions; its existing `tests/tfilepathrequires.nim` uses `unittest`, so apply that repository's practice there.

## Issue forms and a useful PR body

This Nim checkout contains YAML issue forms for bugs and feature requests. I found no repository-specific PR template in the inspected checkout. That is a bounded observation about this repository, not a guarantee about all organizational defaults or future GitHub UI behavior.

The bug form asks for version/OS/architecture, a description with a minimal repro, current output, expected output, workarounds, and additional information. Include the full development commit hash. For a conceptual mismatch, state the intended contract as a question and cite the manual/source, rather than describing an unadjudicated preference as settled language law.

The feature form points detailed language proposals to [nim-lang/RFCs](https://github.com/nim-lang/RFCs) and explicitly asks about alternatives and backward compatibility. This is relevant to witness selection, global associated-type unification, or a new callback-composition API; they should not be hidden inside an apparently mechanical bugfix.

The following is an internal suggested structure, **not an upstream-mandated template**:

```markdown
## Problem

<Small concrete failure and why it matters.>
Refs/fixes #<existing issue>.

## Change

<Where the invariant is repaired, and why this phase/API owns it.>

## Compatibility

<Programs, overload choices, callbacks, or ownership behavior affected.>
<Any intentional limitations, rollout choice, or unresolved policy.>

## Validation

- Failing baseline: <commit and smallest command>.
- Fixed result: <command and expected behavior>.
- Focused regression/category checks: <what actually ran>.
```

For a pure documentation PR, the problem and exact corrected contract may fit in a few paragraphs. Do not force boilerplate sections that add no information.

## Observed review patterns

### Sampling method

I read the latest **100 line-review comments ordered by update time**, covering **37 PRs**. Their creation dates span 2026-08-17 through 2026-11-09; 55 have GitHub member/owner association. Bot/Copilot suggestions were not counted as maintainer policy. I also read issue-level discussion on directly relevant PRs, particularly #26650, #19658 and #25567.

This is a bounded qualitative sample, not a statistical ranking of all maintainers' priorities. Each lesson below names the actual discussion so it can be checked in context. [review-evidence.json](review-evidence.json) preserves the selection, dates and paraphrases; raw API retrievals are in the ignored `.build/` directory.

### Repair the existing implementation before replacing it

In [UTF-8 PR #26650](https://github.com/nim-lang/Nim/pull/26650#issuecomment-6686987974), Araq objected to the proposed rewrite's performance and asked for a fix to the existing implementation. The author then changed to small range checks in the existing byte-class branches. This is directly applicable to our UTF-8 finding, and it already has an active contribution to work with.

In [#26667](https://github.com/nim-lang/Nim/pull/26667#discussion_r4514013112), Araq flagged duplicated logic. In [#26587](https://github.com/nim-lang/Nim/pull/26587#discussion_r4436907269), he asked for the existing `IntSet`/`containsOrIncl` pattern. Before adding helpers or special-case collections in the concept fixes, look for the compiler's existing matching and set operations.

### Put a check in the phase that owns the invariant

In [#26085](https://github.com/nim-lang/Nim/pull/26085#discussion_r4132053148), Araq objected to checking invalid generic instantiations inside instantiation rather than the dedicated validation location. In [#26624](https://github.com/nim-lang/Nim/pull/26624#discussion_r4493316297), he rejected following calls into callee bodies when the effect system already records the needed information.

For our static-bound and concept-effect findings, this argues for identifying the authoritative type/effect relation and preserving its phase ordering. A locally convenient condition is not enough if it bypasses the compiler's established representation or repeats semantic analysis.

### Preserve data invariants instead of repairing outputs repeatedly

In [#26279](https://github.com/nim-lang/Nim/pull/26279#discussion_r4102194625), Araq preferred a data structure that keeps the required ordering over adding another sorting pass. [#26196](https://github.com/nim-lang/Nim/pull/26196#discussion_r3973540567) makes a similar point about preserving order in the serialized format.

For the layout cache, the corresponding question is whether the candidate-dependent type graph is isolated or invalidated correctly. Adding a special case only at one `sizeof` call risks leaving `alignof` and dependent tuple layouts stale.

### Scope compatibility changes to the actual affected types or API

In [#26302](https://github.com/nim-lang/Nim/pull/26302#discussion_r4157994730), Araq rejected a compiler-wide change and asked for `.byref` on the specific required types. In [#26216](https://github.com/nim-lang/Nim/pull/26216#discussion_r4028073402), he objected that a `nimbase.h` change would affect arbitrary C++ consumers including that header.

The especially relevant precedent is [#19658](https://github.com/nim-lang/Nim/pull/19658): a previous attempt to stop `withTimeout` clobbering callbacks was left unmerged after disagreement over whether changing which callbacks run was a permissible runtime bugfix. Arnetheduck argued for an additive API/deprecation; Zah disputed preserving erroneous behavior; Araq emphasized runtime versus compile-time compatibility. There was no unified conclusion that a one-line replacement was ready to merge. See [the timeout investigation](../runtime_generics/timeout-observers.md).

### Keep control flow readable and split unrelated follow-ups

In [#26290](https://github.com/nim-lang/Nim/pull/26290#discussion_r4240618969), Araq requested a rewrite of control flow with too many `break`/`continue` paths. In [#26270](https://github.com/nim-lang/Nim/pull/26270#discussion_r4105911867), he accepted an idea but explicitly asked for a follow-up PR.

That supports separate contributions for declaration modes, effects, scope binding, and type representation, even when they all live near concepts. A regression matrix may be broad; the implementation PR should still have a coherent invariant.

### Performance claims should explain the relevant cost

[#26226](https://github.com/nim-lang/Nim/pull/26226#discussion_r4090305124) received a performance concern; the [author's measured comparison](https://github.com/nim-lang/Nim/pull/26226#discussion_r4102794519) explained the scan's cost relative to existing work and why deduplicating data first would lose relevant overloads, followed by maintainer acceptance. The same PR also received an objection to persistent compiler logging.

For layout-cache or matching fixes, useful measurements concern repeated matching and generic-heavy compilation, accompanied by correctness controls. For VM/global fixes, use live-allocation counts or ownership events, not just RSS. Keep investigation instrumentation in our notes; do not leave ad hoc logging in an upstream compiler patch.

## How to approach the next round politely

1. Recheck the target branch and open issues/PRs immediately before starting each fix. A clear existing overlap is more useful than a new issue duplicating it.
2. Post a concise reproducer and precise contract question when semantics are disputed. In particular, do this before globally tightening declarations, changing static type identity, or altering callback execution.
3. Carry the maintainer's likely review question in the PR: why this phase, why this invariant, why this scope, what compatibility changes, and what regression demonstrates it.
4. Keep existing behavior controls beside negative tests. Avoid enormous output dumps, speculative claims of comprehensive safety, or unrelated cleanup.
5. If CI fails for a known unrelated reason, document that evidence and ask maintainers about rerunning the relevant job; repeated empty pushes trigger unnecessary whole-PR work.

This round prepared evidence and contribution guidance only. No issue, comment, review, PR, branch push, or maintainer message was sent.

