# Nim defect investigations — 10 November 2026

**Maintained fork:** see [`../FORK.md`](../FORK.md) for the current compiler branch,
upstream base, individual defect fixes, and current validation. This packet is
the preserved historical investigation; its dates and original observations
remain unchanged below.

**Current `pedro/devel` status (December 2026):** Many of the compiler and
stdlib defects analyzed below have since been fixed on `pedro/devel` — including
the December 11 move-only diagnostics for `nim check` and `system.compiles`
(`90e3941a3`, `675b5f4f8`, `bdf3ff89e`) and the December 15 stdlib,
static-inference, and concept fixes (`f49cb758d`..`7c0e34c30`). See
[`defects/README.md`](defects/README.md) for the complete index of integrated
fixes and [`concepts/README.md`](concepts/README.md) for the current concept
status matrix, unlocked patterns, and remaining open items.

This packet records the initial investigation of reports under `/bprojs/nim_agent_guides/defects/` against the requested source checkout `/bprojs/nim_repo/`. It contains source traces, reduced programs, successful controls, observed outputs, fix considerations, compatibility risks and proposed contribution boundaries. **The initial round applied no fixes and made no upstream submissions.**

The subsequent minimal-fix round is indexed in [prepared_prs/README.md](prepared_prs/README.md), with independent PR branches, validation and complete suggested descriptions. The investigation findings below describe their original baseline; prepared patches live in the separate worktrees listed in that index.

## Start here

| Area | Entry point | What it covers |
|---|---|---|
| Concepts | [concepts/README.md](concepts/README.md) | Layout caches, declaration contracts, expression binding, refinement, receiver modes and matching semantics |
| Runtime and static generics | [runtime_generics/README.md](runtime_generics/README.md) | Channel ownership, timeout observers, UTF-8, static range/type identity, arithmetic inference crashes |
| VM and interop | [vm_interop/README.md](vm_interop/README.md) | Callback effects, managed globals, process arguments, object conversion, foreign cstrings, documentation contracts |
| Tooling and Nimble | [tooling/README.md](tooling/README.md) | Search/patch anchors, local dependency provenance, nested paths, offline index requests and parser help |
| Upstream expectations | [upstream/CONTRIBUTING.md](upstream/CONTRIBUTING.md) | Written rules, issue fields, test style, optional PR-body outline and observed review requests |
| Existing upstream work | [upstream/overlaps.md](upstream/overlaps.md) | Verified issues/PRs that should shape or replace new submissions |
| Suggested implementation divisions | [PR_PLAN.md](PR_PLAN.md) | Independent fix units, prerequisites, blast radius and a practical sequence |

## Most consequential findings

**The sizeof failure is order-dependent cache contamination.** Testing a tiny type before a large one yields true/true; reversing the order yields false/false. Alignment, typedesc and tuple-wrapper forms are affected too. A reused candidate alias changes its child while retaining cached layout, and copied ASTs share type references. The wrapper experiments show affected forms; they do not independently prove that every wrapper owns a persistently stale cache. Fixing the lifetime/invalidation of candidate-dependent layout is more defensible than special-casing one predicate.

**Static range checks and static type identity are separate problems.** `Buffer[4]` retains an int-valued static argument, while `Buffer[Positive(4)]` retains a Positive-valued argument. They are distinct types even when diagnostics print the same name. Separately, values outside `static[range[2..4]]` are accepted in generic constructors, direct static parameters and explicit generic procedure calls. The latter is a bounds contract violation; canonicalizing two valid static arguments is a wider compatibility decision. Existing issues cover both families.

**Several concept failures have distinct phase-local explanations.** An explicit associated type becomes a nested typedesc in `seq[Item]`; the concept pre-pass skips type arguments inside a structured callee such as `helper[T]`; and a named generic constraint takes a matching path that loses invocation context. These should not be bundled with declaration effects or global concept unification. The named-constraint diagnosis remains source-derived rather than demonstrated by a patched compiler.

**Declaration matching is permissive in ways that need a stated contract.** Symmetric matching weakens directional modes, while effect annotations are not compared. An ordinary expression-concept dummy is already mutable, so its ability to call a mutating procedure is not evidence of immutable access being ignored. Receiver wrappers, refinement ranking, binding lifetime, candidate backtracking and witness selection deserve precise expectations before a broad semantic change.

**Runtime ownership defects need ownership-aware fixes.** Built-in ARC/ORC channels discard queued owned values without destruction, including grown/wrapped queues. Direct managed-global replacement loses the previous VM payload. Both have concrete traces, but cleanup must respect live slots, moved-from state, hooks and references; replacing raw memory operations with a superficially similar destroy call is not enough.

**Timeout observation has both technical and policy history.** The wrapper overwrites earlier callbacks at construction and clears later ones when the timer wins. The older behavior-preservation proposal #19658 was left unmerged after compatibility disagreement; merged #25567 added cleanup to reduce retention. Observer preservation, selective removal and lifetime management need to be handled together, with those two failure points separated.

**Foreign cstrings can silently corrupt compile-time meaning.** An external pointer has no VM-managed readable span, and the shared cstring reader produces empty text. Distinct foreign strings therefore compare equal at compile time, while native strcmp shows they differ. A pointer returned into VM-owned string storage works. Diagnosing unsupported reads is a smaller unit than defining support for arbitrary external string ownership, extent and lifetime.

**Some work is already underway upstream.** UTF-8 issue #19333 has open PR #26650. Static range/inference/identity reports overlap #16969, #23343 and #26426. These findings should enrich existing work, not produce duplicate submissions.

## Complete original coverage

The original inventory contains **19 numbered reports**, **10 concept report groups**, and **two concept background notes**. All are covered. The input snapshot is hashed in [input-manifest.json](input-manifest.json).

| Original numbered report | Investigation |
|---|---|
| NIM-CHANNEL-001 | [Queued ownership](runtime_generics/channel-ownership.md) |
| NIM-ASYNC-001 | [Timeout observers](runtime_generics/timeout-observers.md) |
| NIM-UTF8-001 | [UTF-8 boundaries and existing PR](runtime_generics/utf8-validation.md) |
| NIM-GENERIC-001 | [Static arguments: bounds, identity and inference](runtime_generics/static-arguments.md) |
| NIM-GENERIC-002 | [Zero inverse-arithmetic crashes](runtime_generics/static-equations.md) |
| NIM-DOC-CONCEPT-001 | [Subset ordering](concepts/semantics-and-docs.md) |
| NIM-DOC-VM-001 | [Compile-time restrictions](vm_interop/documentation_contracts.md) |
| NIM-DOC-ABI-001 | [CompleteStruct/checkAbi promise](vm_interop/documentation_contracts.md) |
| NIM-DOC-SEARCH-001 | [Search-path first-match behavior](tooling/nimscript_paths.md) |
| NIM-DOC-PATCH-001 | [Imported helper anchor](tooling/nimscript_paths.md) |
| NIM-VM-API-001 | [Callback GC-safety chain](vm_interop/callback_effects.md) |
| NIM-VM-GLOBAL-001 | [Global replacement](vm_interop/global_replacement.md) |
| NIM-VM-EXEC-001 | [execCmdEx argument fidelity](vm_interop/exec_cmd_arguments.md) |
| NIM-VM-CONV-001 | [Object literal keys and context](vm_interop/object_literals.md) |
| NIM-VM-FFI-001 | [Foreign cstring provenance](vm_interop/ffi_cstrings.md) |
| NIMBLE-FILE-001 | [Command context](tooling/nimble.md#local-requirements-check-and-dump) |
| NIMBLE-PATH-001 | [Relative dependency ownership](tooling/nimble.md#nested-relative-file-requirements) |
| NIMBLE-OFFLINE-001 | [Observed offline HTTP request](tooling/nimble.md#offline-index-bootstrap) |
| NIMBLE-DOC-PARSER-001 | [Ignored parser selector](tooling/nimble.md#ignored-parser-option) |

| Original concept report or note | Investigation |
|---|---|
| `sizeof-predicate` | [Layout cache](concepts/layout-cache.md) |
| `declaration-modes` | [Declaration contracts](concepts/declaration-contracts.md) |
| `declaration-effects` | [Declaration contracts](concepts/declaration-contracts.md) |
| `declaration-sink` | [Declaration contracts](concepts/declaration-contracts.md) |
| `associated-parameter` | [Expression binding](concepts/expression-binding.md) |
| `typedesc-callback` | [Expression binding](concepts/expression-binding.md) |
| `shared-binding` | [Explicit-type representation](concepts/expression-binding.md) and [binding lifetime](concepts/semantics-and-docs.md) |
| `expression-receiver-mode` | [Receiver semantics](concepts/semantics-and-docs.md) |
| `refinement-overload` | [Membership versus dispatch](concepts/semantics-and-docs.md) |
| `generic-constructor` | [Inline genericHead and named control](concepts/semantics-and-docs.md) |
| `matching-and-body-selection.md` | [Witness/consumer overload behavior](concepts/semantics-and-docs.md) |
| `matching-order.md` | [First-match binding and backtracking](concepts/semantics-and-docs.md) |

## Baselines, execution and limits

- Guide Nim/compiler/library: **2.4.1**, `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04`.
- Requested Nim/compiler/library: **2.4.1**, `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`.
- Nimble: **0.26.2**, `d891721ba3a81ef2fa398b6dcf0a21924f7b0c85`, a separate existing checkout. Its embedded executable version/hash was verified. This round does not claim a later Nimble HEAD was tested.
- Host: Linux x86-64, GCC 15.3.0. C/ORC was the main configuration; the channel probe was also exercised under ARC. Optional native VM FFI used separately recorded variants.

The new compiler and FFI variant are direct builds, not a complete koch bootstrap fixed-point validation. [compiler-build.json](compiler-build.json) and each area's provenance records identify binaries, dependencies and source. Existing matching-pinned dependency checkouts were reused through ignored build links; no additional source checkout was created.

Initial current-binary runs from a nonstandard location missed normal config discovery. All authoritative current matrices were rerun with correct checkout configuration. This is explicitly documented as setup, rather than counted as a Nim defect.

The recorded packet includes 51 concept invocations per compiler, the runtime/generics original and expanded cases on both compilers, 32 VM/interop observations and controls across both revisions, and 17 tooling/Nimble command records. Intentionally rejected programs and diagnostic probes are expected observations, not passing-suite claims. Generated outputs stay in ignored build directories; durable JSON evidence is explicitly unignored.

The substantive Nim observations persist at the investigation baseline. Some are confirmed implementation defects, some are documentation corrections, and some retain unresolved language/API policy. The reports state which is which. During the initial investigation no proposed fix was applied, no full compiler suite or cross-platform matrix was run, and no proposed regression matrix was presented as already executed. The subsequent branch-specific validation is recorded in [prepared_prs/README.md](prepared_prs/README.md).

## Review and workspace state

Three Astra investigators owned concepts, runtime/static generics, and VM/interop; the coordinator handled tooling/Nimble and upstream practices. Independent source reviews checked the static range findings, layout/expression-binding traces, and VM global/FFI boundaries. A fourth review task audited coverage, command provenance, durable evidence and scope. One cache claim was narrowed during that review because wrapper output alone did not isolate a second cache.

The initial independent audit confirmed coverage and no tracked source changes. Reports remain local under `pedro_notes/`; that investigation round did not commit, push, file issues or message maintainers. The subsequent minimal-fix round creates local commits in the separate worktrees recorded in [prepared_prs/README.md](prepared_prs/README.md), with no upstream submission.

