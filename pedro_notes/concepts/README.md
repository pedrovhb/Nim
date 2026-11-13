# Concept defect investigations

Investigation date: 2026-11-10. **Investigation only: no compiler, standard-library, manual, or test-suite changes were made.** The original guide reports remain unchanged.

## Baselines and reproduction

- Original guide compiler/source: Nim 2.4.1, `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04`.
- Requested checkout and newly built compiler: Nim 2.4.1, `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`.
- Linux amd64, C backend, ORC, threads enabled for the canonical current matrix. All material concept observations persisted on the requested revision.
- The canonical current executable is `/bprojs/nim_repo/bin/nim`, with `--lib:/bprojs/nim_repo/lib`. This is the same generated binary recorded in `../compiler-build.json`. Its standard location also discovers the checkout's installation configuration. An earlier run from `pedro_notes/.build/` produced the same exit statuses and stdout for these concept probes, but was superseded because `--lib` alone does not reproduce installation-config discovery.

From `/bprojs/nim_repo`:

```sh
export PATH="/run/current-system/sw/bin:$PATH"
mkdir -p pedro_notes/concepts/.build/manual
bin/nim c -r --skipUserCfg --skipParentCfg --noNimblePath \
  --hints:off --mm:orc --threads:on --lib:lib \
  --nimcache:pedro_notes/concepts/.build/manual/cache \
  --out:pedro_notes/concepts/.build/manual/repro \
  pedro_notes/concepts/repros/sizeof-predicate/repro.nim
```

For the guide baseline, replace `bin/nim` and `--lib` with the paths under `/bprojs/nim_agent_guides/resources/nim`. The JSON evidence files contain complete argv, exit status, stdout and stderr for each invocation, including intentionally rejected controls:

- [baseline-results.json](baseline-results.json): every original executable concept report, plus the subset-order documentation control.
- [investigation-baseline-results.json](investigation-baseline-results.json): diagnostic reductions, order reversals, outside-concept controls, and new executable reductions of the two background reports.
- [current-results.json](current-results.json): canonical current-compiler replay of the original and diagnostic matrix.
- [followup-results.json](followup-results.json): additional layout-wrapper, receiver, and refinement variants on both revisions.
- [repros/](repros/): original reproduction sources, copied without changing the guide, and additional reductions under `investigation/`.

The completed matrix contains 51 invocations per compiler: 19 original/control cases, 23 diagnostic reductions, and nine final variants. The current split is 42 entries in `current-results.json` plus nine current entries in `followup-results.json`. An additional six-case independent check of the runtime/generics agent's static-argument findings is recorded in [static-arguments-cross-check.json](static-arguments-cross-check.json); it confirms the range violation separately from the normalization question and does not add new concept cases.

The evidence JSON is an observation log, not a passing-test claim: exit 1 is expected for several reductions. The type-dump macro intentionally emits a compiler error to expose the nested type representation. Reproduction runs do not exercise all targets, memory managers, IDE modes, or incremental-compilation modes.

## Findings map

| Original report | Investigation result | Detailed report |
|---|---|---|
| `sizeof-predicate` | Confirmed cross-match layout-cache contamination; size and alignment depend on which type is tested first | [Layout cache](layout-cache.md) |
| `declaration-modes`, `declaration-sink` | Symmetric matching bypasses directional modifier requirements; parameter-mode policy and return-mode correctness need separate treatment | [Declaration contracts](declaration-contracts.md) |
| `declaration-effects` | Declaration matcher does not compare effects; source explicitly leaves `func` purity unresolved | [Declaration contracts](declaration-contracts.md) |
| `typedesc-callback` | Explicit generic callee's type expression is skipped by the concept pre-pass; a typedesc-argument helper succeeds | [Expression binding](expression-binding.md) |
| `shared-binding/repro` | Explicit concrete associated parameter becomes a nested `typedesc[T]`; unrelated to ordinary shared inference | [Expression binding](expression-binding.md) |
| `associated-parameter` | Named generic constraint loses the expression-concept invocation context on the relevant matching path | [Expression binding](expression-binding.md) |
| `shared-binding/nested`, `local_auto` | Bind-once documentation is broader than persistence across independent `is` checks | [Semantics and documentation](semantics-and-docs.md) |
| `expression-receiver-mode` | An unmodified dummy is mutable; explicit `var` retains a wrapper, with concrete/generic differences. Keep contract question open | [Semantics and documentation](semantics-and-docs.md) |
| `refinement-overload` | Membership works, advertised dispatch refinement does not, including `concept ... of` | [Semantics and documentation](semantics-and-docs.md) |
| `generic-constructor` | Inline `genericHead(...)[...]` fails outside concepts too; named head works; existing typetraits example marks inline case unsupported | [Semantics and documentation](semantics-and-docs.md) |
| `matching-and-body-selection` | Newly reproduced: declaration matching does not freeze a witness for subsequent body calls | [Semantics and documentation](semantics-and-docs.md) |
| `matching-order` | Newly reproduced: first successful requirement match commits a binding, without whole-contract backtracking | [Semantics and documentation](semantics-and-docs.md) |
| `NIM-DOC-CONCEPT-001` | Manual reverses the narrower set's specificity; declaration-style implementation selects the narrower contract | [Semantics and documentation](semantics-and-docs.md) |

## Suggested upstream sequence

1. Report the layout-cache issue with the two matching orders and alignment/typedesc/tuple controls. It is the strongest standalone correctness defect.
2. Keep the generic-callee scope hole, concrete associated-type representation leak, and named-constraint invocation loss as separate compiler issues/PRs. They share a subject area, but fail in different phases and need different regression suites.
3. Discuss declaration parameter-mode/effect semantics before tightening compatibility. A writable result requirement is a particularly concrete failure, but blindly making all callable signatures exact would contradict existing permissive matching.
4. Resolve bind-once and expression-refinement promises with maintainers before choosing an implementation repair versus narrowing experimental documentation.
5. Handle the subset-order text correction separately. Treat generic-head composition as a general typetraits/type-expression issue. Keep the newly executable matching-order/body-selection reports as documented limitations unless the language design is deliberately expanded.

Each detailed report distinguishes runtime observations from source-derived diagnosis and an untested fix proposal. No candidate fix was implemented or proven by these experiments.
