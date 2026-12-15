# Concept defect investigations

## Current status on `pedro/devel` (December 2026)

Five of the concept issues diagnosed in the original November 10 investigation
packet are now **FIXED** on `pedro/devel`, alongside the move-only `compiles` /
`nim check` fixes (`bdf3ff89ed`, `675b5f4f8`). The original November 10
investigation record is preserved unchanged below.

### Fixed concept defects

| Issue / Report | Status | Commit | Defect note & regression test |
| --- | --- | --- | --- |
| `declaration-modes`, `declaration-sink`, `declaration-effects` (NIM-Q05, including `sink Self`/`lent Self`) | **FIXED** | `6f38611ba0` | [concept-decl-contracts.md](../defects/concept-decl-contracts.md) · `tests/concepts/tconcept_decl_contracts.nim` |
| `sizeof-predicate` cross-match layout cache (NIM-Q06) | **FIXED** | `7989659fc3` | [concept-layout-cache.md](../defects/concept-layout-cache.md) · `tests/concepts/tconcept_layout_cache.nim` |
| `shared-binding/repro` concrete generic concept param (NIM-Q07) | **FIXED** | `1eda719d32` | [concept-explicit-generic-param.md](../defects/concept-explicit-generic-param.md) · `tests/concepts/tconcept_explicit_generic_param.nim` |
| `typedesc-callback` explicit generic callee `helper[T](act)` (`expression-binding.md` #2) | **FIXED** | `7c0e34c301` | [concept-explicit-generic-callee.md](../defects/concept-explicit-generic-callee.md) · `tests/concepts/tconcept_explicit_generic_callee.nim` |
| `NIM-DOC-CONCEPT-001` subset specificity docs | **FIXED** | `c42a620dd` | [concept-subset-specificity.md](../defects/concept-subset-specificity.md) · `doc/manual.md` |

### Capabilities and patterns now soundly unlocked on `pedro/devel`

- **Compile-time effect, purity, mutability, and ownership contracts in declaration concepts:**
  Declaration concepts enforce explicit `{.raises: [...].}`, `{.noSideEffect.}`,
  `func`, `{.gcsafe.}`, `{.tags: [...].}`, `{.forbids: [...].}`, and directional
  `var`/`sink`/`lent`/`owned` parameter and return modifiers — including command
  syntax `sink Self` and `lent Self` — while keeping unannotated concept slots
  permissive and propagating mode/effect constraints into concept-subset
  overload disambiguation (`6f38611ba0`).
- **Order-independent layout predicates in expression concepts:**
  `sizeof(x)`, `alignof(x)`, `sizeof(T)`, and composite/generic wrappers
  (`tuple`, `array`, `Pair[typeof(x)]`) evaluate each candidate in an isolated
  slot without cross-match cache contamination (`7989659fc3`).
- **Explicit concrete generic concept checks:**
  `seq[int] is HasSeq[int]`, named aliases `type Fixed = HasSeq[int]`, nested
  generic containers, and partial explicit generic arguments bind `Item`
  directly as `int` rather than `typedesc[int]` (`1eda719d32`).
- **Generic helper and callback checks inside expression concept bodies:**
  Explicit generic callees such as `helper[T](act)`, `helper[typeof(x)](act)`,
  static generic arguments, late-bound post-concept generic helpers, and indexed
  concept variables (`x[0](1)`) retain their concept-local bindings
  (`7c0e34c301`).
- **Compile-time move-only verification (`compiles(...)` & `nim check`):**
  `compiles(...)` (`bdf3ff89ed`, `tests/compiles/tcompiles_moveonly.nim`) and
  `nim check` (`675b5f4f8`, `tests/destructor/tnimcheck_moveonly.nim`) now
  diagnose forbidden copies of move-only types whose `=copy`/`=dup` hook carries
  `{.error.}`.

### Remaining open concept items

1. **Expression concept `concept var x` evaluates `sizeof(x)` as pointer size (`tyVar`):**
   - *Minimal reproducer:*
     ```nim
     type
       Big = array[2, int] # 16 bytes on 64-bit
       SmallVar = concept var x
         sizeof(x) <= 8
     static:
       echo Big is SmallVar # true (sizeof(x) evaluates sizeof(tyVar) == 8)
     ```
   - *Cause & workaround:* `concept var x` retains a `tyVar` wrapper on `x` (see
     [semantics-and-docs.md](semantics-and-docs.md#receiver-modes-an-unmodified-dummy-is-not-immutable)),
     so `sizeof(x)` reports pointer size rather than the dereferenced value
     size. Use `sizeof(typeof(x))` (or `concept x` when an explicit `var` dummy
     wrapper is not needed).
2. **Named constrained generic parameter loses expression-concept context (`expression-binding.md` #3):**
   - *Minimal reproducer:*
     ```nim
     type Reader[Item] = concept var x
       x.read() is Item
     proc named[Item; Input: Reader[Item]](input: var Input): Item =
       input.read() # Error: Reader: undeclared identifier: 'Item'
     ```
   - *Workaround:* Use a direct concept parameter
     `proc direct[Item](input: var Reader[Item]): Item`, or constrain with a
     concrete argument `proc fixed[Input: Reader[int]](input: var Input): int`.
3. **Documented language-policy / design boundaries** (tracked in
   [semantics-and-docs.md](semantics-and-docs.md)): bind-once persistence across
   independent `is` checks, expression-concept refinement overload ranking,
   inline `genericHead(T)[U]` type application, declaration witness freezing,
   and whole-contract backtracking.

---

## Historical November 10 investigation record

Investigation date: 2026-11-10. **The historical record below documents the initial investigation only (no compiler, standard-library, manual, or test-suite changes were made during that round).** The original guide reports remain unchanged.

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

| Original report | Investigation result | `pedro/devel` status | Detailed report |
|---|---|---|---|
| `sizeof-predicate` | Confirmed cross-match layout-cache contamination; size and alignment depend on which type is tested first | **FIXED** (`7989659fc3`; `concept var x; sizeof(x)` pointer-size quirk remains open) | [Layout cache](layout-cache.md) |
| `declaration-modes`, `declaration-sink` | Symmetric matching bypasses directional modifier requirements; parameter-mode policy and return-mode correctness need separate treatment | **FIXED** (`6f38611ba0`, including `sink Self`/`lent Self`) | [Declaration contracts](declaration-contracts.md) |
| `declaration-effects` | Declaration matcher does not compare effects; source explicitly leaves `func` purity unresolved | **FIXED** (`6f38611ba0`) | [Declaration contracts](declaration-contracts.md) |
| `typedesc-callback` | Explicit generic callee's type expression is skipped by the concept pre-pass; a typedesc-argument helper succeeds | **FIXED** (`7c0e34c301`) | [Expression binding](expression-binding.md) |
| `shared-binding/repro` | Explicit concrete associated parameter becomes a nested `typedesc[T]`; unrelated to ordinary shared inference | **FIXED** (`1eda719d32`) | [Expression binding](expression-binding.md) |
| `associated-parameter` | Named generic constraint loses the expression-concept invocation context on the relevant matching path | **OPEN** (workaround: direct `Reader[Item]` or fixed `Reader[int]`) | [Expression binding](expression-binding.md) |
| `shared-binding/nested`, `local_auto` | Bind-once documentation is broader than persistence across independent `is` checks | Open (design boundary) | [Semantics and documentation](semantics-and-docs.md) |
| `expression-receiver-mode` | An unmodified dummy is mutable; explicit `var` retains a wrapper, with concrete/generic differences. Keep contract question open | Open (contract question; also causes `concept var x; sizeof(x)` pointer size) | [Semantics and documentation](semantics-and-docs.md) |
| `refinement-overload` | Membership works, advertised dispatch refinement does not, including `concept ... of` | Open (design boundary) | [Semantics and documentation](semantics-and-docs.md) |
| `generic-constructor` | Inline `genericHead(...)[...]` fails outside concepts too; named head works; existing typetraits example marks inline case unsupported | Open (type-expression limit) | [Semantics and documentation](semantics-and-docs.md) |
| `matching-and-body-selection` | Newly reproduced: declaration matching does not freeze a witness for subsequent body calls | Documented limitation | [Semantics and documentation](semantics-and-docs.md) |
| `matching-order` | Newly reproduced: first successful requirement match commits a binding, without whole-contract backtracking | Documented limitation | [Semantics and documentation](semantics-and-docs.md) |
| `NIM-DOC-CONCEPT-001` | Manual reverses the narrower set's specificity; declaration-style implementation selects the narrower contract | **FIXED** (`c42a620dd`) | [Semantics and documentation](semantics-and-docs.md) |

## Suggested upstream sequence

1. Report the layout-cache issue with the two matching orders and alignment/typedesc/tuple controls. It is the strongest standalone correctness defect.
2. Keep the generic-callee scope hole, concrete associated-type representation leak, and named-constraint invocation loss as separate compiler issues/PRs. They share a subject area, but fail in different phases and need different regression suites.
3. Discuss declaration parameter-mode/effect semantics before tightening compatibility. A writable result requirement is a particularly concrete failure, but blindly making all callable signatures exact would contradict existing permissive matching.
4. Resolve bind-once and expression-refinement promises with maintainers before choosing an implementation repair versus narrowing experimental documentation.
5. Handle the subset-order text correction separately. Treat generic-head composition as a general typetraits/type-expression issue. Keep the newly executable matching-order/body-selection reports as documented limitations unless the language design is deliberately expanded.

Each detailed report distinguishes runtime observations from source-derived diagnosis and an untested fix proposal. No candidate fix was implemented or proven by these experiments.
