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
| Open-world operations over both a context/backend and a domain type, without registries or `mixin` clutter | [Open Dispatch and Dual-Generic Fallbacks](open-dispatch-and-fallbacks.md) | Two-sided `typeBoundOps`, dual-generic fallback lattice, declaration `concept` inheritance |
| Heterogeneous runtime collections over unrelated types without `RootObj` inheritance or raw pointers | [VTable Erasure over `typeBoundOps`](vtable-erasure-over-typeboundops.md) | Declaration `concept` + pure-closure vtable record (`erase[T: C](sink T)`) across C, VM, and JS |
| Ambient configuration (depth caps, budgets, flags) threaded down recursive traversals cleanly on C, VM, and JS | [Monotonic Value Contexts](monotonic-value-contexts.md) | Immutable value `RootObj` subtypes, generic `narrowChild[C: CtxBase]`, sentinel-safe tightening |
| Protocol tokens, leases, or obligations that must be explicitly discharged on every exit without losing `seq`/`string` or `doAssert` | [Modulo-Defect Linear Types](modulo-defect-linear-types.md) | `{.error.}` hooks under modulo-`Defect` discharge, `{.requiresInit.}`, `lent` getters, ARC/ORC + JS safe moves |
| Multi-phase linear state machines or wrapper records owning linear obligations across `sink` calls | [Linear Typestate and Composition](linear-typestate-and-composition.md) | Distinct phase types, structural composite linearity, exception-guarded `sink` argument staging |
| Incremental builders whose buffers move into an immutable snapshot in O(1) while rejecting use-after-freeze | [Freeze-on-Move Builders](freeze-on-move-builders.md) | Affine `=copy {.error.}` builders with normal `=destroy`, `freeze(ensureMove(b))`, VM-safe `lent` views |
| Cyclic/parent-linked trees or zero-copy slices portable across C ARC/ORC, Nim VM `const`, and JS | [Portable Spans and Index Arenas](portable-spans-and-index-arenas.md) | 1-based `distinct uint32` handles (`0` = invalid), `(off, len)` spans, empty-safe `toOpenArray` bounds |
| Custom-pragma domain schemas with compile-time validation and zero runtime AST/reflection overhead | [Staged `const` Reflection and Pragma Schemas](staged-const-and-pragma-schemas.md) | Isolated pragma submodules, grouped pragma extraction, `compiles(...)` probes, staged `const` descriptors |
| Composable lazy pipelines (`map`, `filter`, `zip`) with zero heap allocations and deterministic early-`break` cleanup | [Cross-Target Pull Streams](cross-target-pull-streams.md) | Value-state `next(c, dst): bool` cursors, generic combinators, thin `items` adapter across C, VM, and JS |
| Pure or linear-typed libraries targeting C (ARC/ORC), Nim VM, and JS with zero silent backend drift | [Cross-Target Verification](cross-target-verification.md) | `const vmDigest == runSuite()` 3-engine oracle and diagnostic-pinned negative compile-time tests |
| WebAssembly Component Model (WASI Preview 2) reactors exporting WIT interfaces and linear resources with ARC/ORC | [WASI and WebAssembly Component Model Reactors](wasi-component-model.md) | `--os:wasi --noMain:on`, `wit-bindgen c`, `GC_ref`/`GC_unref` resource destructors, Canonical ABI boundary copies |

## Editorial Bar for New Entries

Keep this directory high-signal. Add a new guide only when a pattern clears all
four gates:

1. **Non-obvious failure mode.** Someone writing idiomatic Nim from the manual
   alone would plausibly hit subtle shadowing, slicing, leaks, or backend drift.
2. **Cross-domain reusability.** Phrase examples around minimal, domain-agnostic
   types rather than a single downstream library's domain vocabulary.
3. **Uniform five-section structure** (~120–235 lines):
   *When to Reach for This*, *The Naive Trap*, *The Pattern*,
   *Why It Works & Key Invariants*, and *Pitfalls & When Not to Use It*.
4. **Verified code (fast iterate, full lockdown).** During active drafting,
   iterate rapidly on a single target (`nim check` + `nim r --cc:ftlc`). Before
   committing a pattern or library change, verify every portable positive
   snippet with zero warnings across the full 4-config lockdown matrix (C
   `--mm:arc`, C `--mm:orc`, `-d:release`, `nim js`, and Nim VM `const` oracle;
   native-only host harnesses are labeled explicitly and checked on C ARC/ORC)
   and confirm every negative snippet fails with the exact documented diagnostic
   (see [Cross-Target Verification](cross-target-verification.md)).
