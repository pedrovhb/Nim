# Nim Architectural Patterns (Fork Guidance)

Evergreen architectural patterns for designing libraries, APIs, and systems in
Nim on `pedro/devel`.

This directory complements the language manuals and fork history without
duplicating either:

- **Language & experimental semantics** live in [`../manual.md`](../manual.md),
  [`../manual_experimental.md`](../manual_experimental.md), and
  [`../destructors.md`](../destructors.md).
- **Historical compiler bug fixes and open compiler investigations** live in
  [`../../pedro_notes/defects/`](../../pedro_notes/defects/README.md).
- **Reusable design patterns** whose failure modes are non-obvious—and would
  otherwise have to be rediscovered—live here.

Consult this index early when making architectural or API design decisions in
Nim, not only when modifying the compiler.

## When to Reach for Each Pattern

| Architectural Signal | Pattern Guide | Core Mechanism |
| --- | --- | --- |
| Open-world operations over both a context/backend and a domain type, without registries or `mixin` clutter | [Open Dispatch and Dual-Generic Fallbacks](open-dispatch-and-fallbacks.md) | Two-sided `typeBoundOps`, dual-generic fallback lattice, declaration `concept` seeding |
| Ambient configuration (depth caps, budgets, flags) threaded down recursive traversals cleanly on C, VM, and JS | [Monotonic Value Contexts](monotonic-value-contexts.md) | Immutable value `RootObj` subtypes, generic `narrowChild[C: CtxBase]`, sentinel-safe tightening |
| Protocol tokens, leases, or obligations that must be explicitly discharged on every exit without losing `seq`/`string` or `doAssert` | [Modulo-Defect Linear Types](modulo-defect-linear-types.md) | `{.error.}` hooks under modulo-`Defect` discharge, `{.requiresInit.}`, `lent` getters, ARC/ORC + JS safe moves |
| Pure or linear-typed libraries targeting C (ARC/ORC), Nim VM, and JS with zero silent backend drift | [Cross-Target Verification](cross-target-verification.md) | `const vmDigest == runSuite()` 3-engine oracle and diagnostic-pinned negative compile-time tests |

## Editorial Bar for New Entries

Keep this directory high-signal. Add a new guide only when a pattern clears all
four gates:

1. **Non-obvious failure mode.** Someone writing idiomatic Nim from the manual
   alone would plausibly hit subtle shadowing, slicing, leaks, or backend drift.
2. **Cross-domain reusability.** Phrase examples around minimal, domain-agnostic
   types rather than a single downstream library's domain vocabulary.
3. **Uniform five-section structure** (~120–220 lines):
   *When to Reach for This*, *The Naive Trap*, *The Pattern*,
   *Why It Works & Key Invariants*, and *Pitfalls & When Not to Use It*.
4. **Verified code.** Every portable positive snippet compiles and runs with
   zero warnings across C (`--mm:arc`, `--mm:orc`), Nim VM (`const`), and
   `nim js` (native-only host harnesses are labeled explicitly and checked on
   C ARC/ORC); every negative snippet fails with the exact documented diagnostic.
