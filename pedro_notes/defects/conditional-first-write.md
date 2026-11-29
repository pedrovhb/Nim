# An unsound first-write proof can discard existing ownership

## Symptom

ARC and ORC can lose an owned value when a variable is initialized on some
control-flow paths and assigned a replacement afterward, or when ownership was
stored through an escaped address. The ordinary assignment does not release the
previous value. This affects local variables, procedure
results, and aggregates initialized through a field. Calling `GC_fullCollect`
cannot repair the lost ownership accounting.

The defect is independent of the explicit-return shortcut in
`injectdestructors.genSink`. The minimal control still fails with the candidate
compiler containing only that return correction.

## Reproducer and expected behavior

```nim
proc example(initialize: bool) =
  var value: Item
  if initialize:
    value = makeItem()
  value = makeItem()
```

When `initialize` is true, the final assignment must release the first item; the
second item must be released when the local variable leaves scope. When false,
the final assignment must safely initialize the default-valued variable.

The native reproducer at
`../validation/2026-11-14/return-review/conditional_assignment.nim` counts
destruction of four old/replacement pairs: local assignment, ordinary result
assignment, explicit return, and partial aggregate initialization. Both the
maintained baseline compiler and the return-only candidate print:

```text
[0, 0, 1, 0, 1, 0, 1, 0, 1]
```

Index zero is unused. The old items at indices 1, 3, 5, and 7 are not destroyed;
the four replacements are destroyed. Every index from 1 through 8 should be 1.
The focused upstream-style regression also fails its ownership-balance check on
the same baseline.

These are failures of the existing maintained compiler, not claims of a fresh
pristine-upstream rebuild. Compiler hashes, full arguments, source hashes, and
outputs are recorded in the validation files.

A second independent reproducer uses an ordinary pointer alias without a cast:

```nim
var value: Item
let alias = addr value
alias[] = makeItem()
value = makeItem()
```

Before the correction, the ARC control creates two payloads and destroys only
one. ARC has no cycle collector, so this subcase does not depend on cycle
discovery. The fixture and receipt are preserved as `pointer_alias.nim` and
`pointer-alias-baseline.json` under
`../validation/2026-11-14/conditional-first-write/`.

## Cause

`compiler/sempass2.nim` uses `TEffects.init` to track definite initialization.
Conditional branches intersect that information, and non-exhaustive branches
discard their added entries. Loops and exception paths also restore prior
definite-initialization state.

`initVar` previously treated absence from that set as proof of a first write.
It added `nfFirstWrite`, allowing destructor injection to replace an owning sink
with a raw assignment. Absence of *definite* initialization only means that some
path might not initialize the variable. It does not prove that no earlier path
stored an owning value.

Field writes are relevant too: semantic tracking visits the base variable when
processing a field access. Its possible ownership must survive a later branch
merge even when full definite initialization does not.

Taking a variable's address deliberately bypasses definite-initialization checks
through `useVarNoInitCheck`. That permits a caller to initialize the variable
through the pointer, but previously left the later direct assignment eligible
for an unsafe first-write optimization.

## Correction

This section describes the original local correction of 14 November 2026; see the reconciliation section for the current code.

A separate `maybeInitialized` set records local symbols that have already been
initialized or observed during this procedure's analysis. This conservative
history survives branch and loop resets. `initVar` permits `nfFirstWrite` only
when the symbol has no earlier entry in this history and the existing lexical
scope condition also holds.

The history is updated for ordinary initialization, variable use through
`useVarNoInitCheck` (including field bases and escaped addresses), and `new` calls
whose required fields prevent them from
counting as complete definite initialization. Existing definite-initialization
state, its branch intersections, diagnostics, and out-parameter checks are left
in place.

## Validation

`tests/arc/tconditional_first_write.nim` covers ordinary assignment after:

- a conditional branch that may not initialize;
- an `if`/`else` with an empty branch, and a fully initializing `if`/`else`;
- a case statement with both initializing and non-initializing alternatives;
- zero, one, and multiple iterations of `for` and `while` loops;
- both normal and caught-exception exits from a `try` block;
- a partial aggregate-field write and a `new` allocation;
- assignment through a mutable parameter or an ordinary pointer alias.

It also checks custom move-only hooks, paths that never initialized the old
value, and preservation of sink elision for a proven straight-line first write
and fresh locals declared inside a loop.
The test matrix covers ARC and ORC with both `goto` and `setjmp` exceptions.

All four focused matrix entries pass with the shared compiler, whose SHA256 is
`61fa7c60a819974bac46559f0c479a0a2c228e11926f4ed935522e0398e537b0`.
The conditional minimal control now destroys all eight payloads, and the ARC
pointer-alias control creates and destroys exactly two payloads.

Existing `tests/init/tproveinit.nim` and `tests/init/tlet.nim` both compile and run
successfully. The `tuninit1.nim` and `tinitchecks_v2.nim` check controls preserve
all four baseline warning messages exactly, including the out-parameter
definite-initialization warning.

Receipts are under `../validation/2026-11-14/conditional-first-write/`. The shared
compiler contains the independently committed return correction, this first-write
correction, and a candidate constructor-staging correction. Each component's
source hash is recorded. The first-write source hash tested here is
`42f10639eefa9ab61a7c3d826a720a591ecde93560c084a9d09c13ac482ea321`.
The focused first-write test does not exercise throwing constructor fields; those
have separate validation and must not be inferred to pass from these receipts.

## Reconciliation with upstream #26725

Upstream fixed the plain-assignment part of this defect in `a3e9c672dc5612852399a3f58dcec64029f47a02` (nim-lang/Nim #26725).
It adds `TEffects.written`, the locals written on some path so far.
The branches of an `if` or `case` each start from the state before the statement, and their union is kept afterwards, so `if c: x = a else: x = b` keeps both first writes.

Upstream's change alone does not cover this document's field-write, `new` and address cases: a compiler built from clean upstream `142437fc7e24ea65f8973e07811c7bc91c9a4c0d` fails `tests/arc/tconditional_first_write.nim` at its ownership-balance assertion in all four matrix entries.

The 29 November 2026 upstream merge therefore replaced the local `maybeInitialized` set with upstream's `written` and kept only the local additions upstream lacks.
`markWritten` records a local in `written` from `useVarNoInitCheck` (field bases and escaped addresses) and from the `new` path that does not count as definite initialization.
Ordinary assignments are recorded by upstream's code in `initVar`.
The fork's remaining difference from upstream in `compiler/sempass2.nim` is `markWritten` and its two call sites.

The merged compiler passes all four entries of `tests/arc/tconditional_first_write.nim` and both entries of upstream's `tests/arc/t26725.nim`.
See the [refresh record](../validation/2026-11-29-upstream-refresh/README.md).

## Limits

Uses recorded through `useVarNoInitCheck` include plain reads, so a local that is read before an assignment in the same branch sequence keeps its sink where a more precise analysis could omit it.
Mutually exclusive `if`/`case` branches no longer pessimize each other; that precision comes from upstream's branch handling.
Straight-line first writes retain their optimization.

The explicit-return shortcut and exception cleanup of staged constructor fields
are separate defects and have separate corrections. The regression here uses
ordinary assignments so its core ownership checks do not depend on either fix.
