# Suggested fix and contribution divisions

This is the original investigation's division plan. The later [minimal-fix preparation round](prepared_prs/README.md) records the selected implementations, branches, tests and suggested PR descriptions; the remaining candidates below are still proposals. The divisions are based on the reports and [observed upstream expectations](upstream/CONTRIBUTING.md), not on an assumption that a small source diff implies a small semantic change.

## Original starting sequence (superseded for this batch)

The current round follows the narrower [minimal-fix selection](prepared_prs/README.md). In particular, the substantial compiler work below is deferred.

1. **Use existing upstream work where it overlaps.** UTF-8 already has open PR #26650; static bounds/inference/identity already have issues #16969/#23343/#26426. Recheck status before investing in a competing change.
2. **Start an implementation round with static-equation crash hardening and a small documentation correction.** The arithmetic bug has a normal rejection path and clear positive/negative controls. It does not require inventing an inference policy. Documentation corrections offer another bounded way to establish review expectations.
3. **Give layout-cache isolation its own focused compiler effort.** It is the strongest newly reduced concept correctness defect, but the shared type graph and nested matching make it more subtle than clearing one field.
4. **Proceed with phase-local binding and VM interoperability repairs in separate branches/PRs.** Avoid accumulating unrelated concept or VM changes behind one successful test.
5. **Keep ownership/lifetime work and semantic decisions explicit.** Channels, globals, async cleanup and foreign pointers need targeted invariants. Declaration/effect compatibility, static canonicalization, witness selection and global binding policy need an upstream design position before broad enforcement.

Do not submit this whole investigation directory as a compiler fix. An upstream PR should include the relevant patch, focused regression, concise rationale and necessary documentation. Keep unrelated investigation material here.

## Compiler correctness units

| Suggested unit | Root cause / scope | Key correctness and compatibility boundary | Regression direction |
|---|---|---|---|
| Guard zero inverse-arithmetic steps | `sigmatch.inferStaticParam`, multiplication and numerator-division cases | Use existing inference rejection; do not assign arbitrary values or redefine uniqueness | Both multiplication operand positions, zero inferred divisor, nonzero divisible/nondivisible cases, explicit argument, existing lossy-division control |
| Isolate candidate-dependent concept layout | `semTypeClass`, `matchUserTypeClass`, `computeSizeAlign`, shared type/AST lifetimes | Repair candidate state without discarding valid global layout caching or corrupting nested/reentrant matching | Reverse order, three-candidate sequences, sizeof/alignof, typedesc/tuple forms, match failure/restoration, nested concepts |
| Resolve type arguments in structured concept callees | Concept pre-pass in `semgnrc.semGenericStmt` and structured callee handling | Preserve deferred overload lookup while binding concept-local type arguments; avoid eagerly choosing a callee | `helper[T]`, typedesc-argument control, qualified/templated/generic callee forms, scope shadowing |
| Correct explicit associated-type representation | `matchUserTypeClass` parameter-symbol injection and type-position consumption | Avoid leaking typedesc wrappers into containers without breaking legitimate type-as-value uses | Inferred/explicit parameter, bare/nested seq/tuple/array, typedesc operations, aliases and nested concepts |
| Preserve invocation context for named constraints | `liftParamType`/`typeRel` routes for `[Item; Input: Reader[Item]]` | Diagnosis is source-derived; confirm exact owning layer before patching and preserve explicit bindings | Direct constraint, named constraint, fixed `Reader[int]`, multiple associated parameters, ambiguous candidates |
| Enforce static subrange bounds | Existing issue #16969; static argument matching/constant-conversion path | Bounds rejection can be repaired independently from canonicalizing all valid static arguments | Below/above and valid endpoints in type constructor, direct static formal and explicit proc generic; normal conversion controls |

Detailed support: [concepts](concepts/README.md), [static equations](runtime_generics/static-equations.md), [static arguments](runtime_generics/static-arguments.md).

The layout report demonstrates shared alias cache contamination and affected composite forms. It does **not** prove an independently persistent composite cache in every case. A fix should test dependent type forms without presenting an uninstrumented internal-lifetime hypothesis as established fact.

## Runtime ownership and asynchronous behavior

| Suggested unit | Why independent | Required care |
|---|---|---|
| Built-in channel pending-value destruction | Typed queue cleanup is separate from channel API redesign and the external threading package | Visit only live ring entries; respect moved-from slots, growth, wrap, ARC/ORC, user destructors and non-concurrent close |
| Selective cleanup after a timeout | Deadline-path removal was added by merged #25567 to address retained callbacks/futures | Remove only the wrapper's observer or sever its owned state; preserve other observers, callback order, already-scheduled calls, source errors and bounded retention |
| Callback-preserving timeout API/compatibility | Initial `callback=` replacement has the prior unmerged #19658 debate | Decide whether to change behavior, add an API or use a migration mechanism; do not silently make that policy choice inside cleanup work |
| UTF-8 range checks | Existing open PR #26650 already addresses the same validator | Review current patch and add only missing coverage; preserve first-invalid-position behavior and callers' fallbacks |

The two timeout units are conceptually separable but must share a coherent lifetime model. A tiny `addCallback` change does not fix deadline clearing, and deleting all cleanup can reintroduce retention. Whether they land together or sequentially should follow the agreed API strategy, not the desire to minimize line count.

Detailed support: [channel ownership](runtime_generics/channel-ownership.md), [timeout observers](runtime_generics/timeout-observers.md), [UTF-8](runtime_generics/utf8-validation.md).

## VM and interop units

| Suggested unit | Proposed boundary | Main trap |
|---|---|---|
| Preserve GC-safety through comment hooks | Start with concrete getter/setter and indirect hook effect types | Do not remove the public callback contract or use a broad effect cast before locating the lost information; GC-safety does not establish arbitrary thread-safe VM access |
| Managed-global replacement | Release/replace the old VM value through the correct ownership operation | Raw zeroing loses ownership; generic `destroyValue` explicitly omits hooks/refs, and aliasing/conversion failure need review |
| execCmdEx callback argument fidelity | Forward supported strings/options and deliberately convert environment state | `workingDir`/`input` are simpler than `StringTableRef`; nil versus empty env and returned errors need parity |
| Object literal interoperability | Make producer/consumer agree on named fields and context | Fresh identifier caches have incompatible IDs; preserve destination schema, inheritance and variant-field rules |
| Invalid-cstring read diagnostics | Stop unsupported external reads silently becoming valid-looking empty text | Shared helper also serves equality and exceptionName; avoid breaking error reporting recursively |
| Foreign-cstring return support | Define readable extent, ownership, lifetime and aliasing for foreign memory | This is more than a diagnostic change; VM-owned interior pointers already work and must remain valid |

Keep global replacement, object conversion and FFI changes separate even though all involve VM values. They repair different invariants and have different regression prerequisites. Compiler-API tests should build against the selected source revision, and optional libffi tests need explicit feature/dependency setup.

Detailed support: [VM/interop index](vm_interop/README.md).

## Documentation and semantic decisions

### Small documentation candidates

- Correct the declaration-concept subset explanation's reversed specificity.
- Replace blanket compile-time reference/cast prohibitions with operation-specific supported and unsupported cases.
- Clarify that `completeStruct` is the binding author's exact-layout promise and optional ABI checking currently checks total size, not every field offset.
- Remove the compiler guide's contradiction between ambiguity rejection and first-match import lookup.
- Clarify the actual `patchFile` anchor, or first obtain an upstream decision if lexical helper-relative behavior is intended.
- In Nimble, correct the advertised parser selector/default; decide how to retain or deprecate the legacy ignored flag.

These are independently understandable corrections. Group only closely related text if doing so keeps review simple; do not mix them into implementation PRs merely because their bugs were investigated in the same session. A completeStruct documentation repair should not grow into a general C/C++ layout verifier.

### Decisions that should precede broad compiler changes

| Topic | Observed implementation fact | Decision needed |
|---|---|---|
| Declaration input and sink modes | Symmetric relation weakens directional checks | Does the declaration promise a usable call, an exact signature, or a directional compatibility relation? |
| Declaration return modes | Writable-result requirement can accept a value result | Define and preserve the concrete writable-result obligation independently of input-mode flexibility |
| Declaration effects / func purity | Matcher does not compare tested effects; source has a purity TODO | Specify which effects form the contract, how empty lists differ from unspecified effects, and how tightening affects accepted programs |
| Static argument canonicalization | Literal int and explicitly typed static arguments can form distinct instances | Choose normalization layer, preserve dependent type relations, and assess cache/overload/serialization consequences; link #26426/#23343 |
| Expression receiver modifiers | Plain dummy is mutable; explicit var wrapper affects matching | Distinguish dummy mutability from the wrapped type's normalization and intended modifier contract |
| Expression refinement ranking | Membership works while overload preference can be ambiguous | Define supported explicit refinement and specificity; arbitrary logical implication is a different problem |
| Binding lifetime | Independent checks do not necessarily retain a shared inferred binding | Define local existential checks versus a shared constraint solution; avoid global unification as an accidental side effect |
| Matching order / consumer witness | First successful requirement binds without whole-contract backtracking; body calls resolve again | Decide whether there should be search, stored witnesses, or documented current behavior; this is not a small bugfix by default |
| Inline genericHead composition | Fails outside concepts; naming the head succeeds | Scope a general type-expression composition improvement separately from the historical Functor example's semantics |

Detailed support: [declaration contracts](concepts/declaration-contracts.md), [expression binding](concepts/expression-binding.md), [semantics and docs](concepts/semantics-and-docs.md).

## Nimble contribution units

All four belong to the Nimble repository, with a fresh pre-implementation retest against its chosen baseline:

1. **Root provenance for check/dump.** Share just enough context with build to validate a local root; preserve forbidden file edges from remote packages and metadata-only side effects.
2. **Owner-relative dependency resolution.** Carry the requiring package's base through discovery and later resolver paths. Preserve useful authored paths for diagnostics/portable metadata; don't just change cwd.
3. **Offline index policy.** Enforce no-network at the fetch boundary while allowing all-local graphs to proceed with absent registry data where possible. Use a loopback request-counter regression.
4. **Parser help/guide alignment.** Correct documentation and handle the legacy switch deliberately. Restoring an old parser mode is a separate design choice.

The first two may share a small context abstraction, but each needs independent failures/controls. Avoid a single “Nimble cleanup” PR combining path identity, parsing policy and network behavior.

## What remains for the deferred candidates

Each unit outside the prepared minimal-fix batch still needs implementation, failing-before/passing-after validation, appropriate affected-category checks and an updated duplicate/PR-status check. For uncertain semantics, first present the reduced behavior and alternatives upstream. The original investigation supplies evidence for those discussions without claiming that the remaining suggested repairs have already been proved.

