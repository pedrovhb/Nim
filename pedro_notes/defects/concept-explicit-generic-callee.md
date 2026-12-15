# Expression concepts: explicit generic callees drop concept-local symbols

## Symptom

Inside an expression-style concept, calling an explicit generic routine such as
`helper[T](act)` or `helper[typeof(x)](act)` failed to match valid candidates
with `undeclared identifier: 'T'` (or `'x'`), even though passing `T` as an
ordinary argument (`helperArg(T, act)`) succeeded.

```nim
proc helper[T](op: proc(x: T): int {.nimcall, raises: [].}) = discard

type NoRaise = concept type T
  helper[T](act)
```

## Root cause

In `compiler/semgnrc.nim::semGenericStmt`, calls in a `withinConcept` context
initialize `first = int ord(withinConcept in flags)` (= `1`) so that the
callable name in `n[0]` stays deferred for late/mixed-in lookup. Because
`qualifiedLookUp` does not handle `nkBracketExpr`, an explicit generic callee
`helper[T]` left `s == nil` and skipped `n[0]` completely — leaving the nested
generic arguments `T` / `typeof(x)` as unbound `nkIdent` nodes that could not
be resolved once the concept declaration scope closed.

## Fix

In `compiler/semgnrc.nim::semGenericStmt` (`nkCall`..`nkCallStrLit`), when
`s == nil`, `fn.kind == nkBracketExpr`, and `withinConcept in flags`:

- Traverse `fn[1 ..< fn.len]` with `semGenericStmt` so concept-local symbols in
  explicit generic arguments (`T`, `typeof(x)`, static expressions) bind to
  their concept dummy symbols.
- For `fn[0]`, open-bind in-scope routines via `symChoice` (or resolve
  non-routine heads like indexed concept variables `x[0](1)` via
  `semGenericStmt`, or dot-qualified heads via `fuzzyLookup`), while leaving
  unresolved heads deferred for late/mixed-in lookup.

## Verification

- Added `tests/concepts/tconcept_explicit_generic_callee.nim` covering
  `helper[T](act)`, `helper[typeof(x)](act)`, multi-parameter + static generic
  callees, late-bound post-concept generic callees, and indexed concept
  variable calls (`x[0](1)`).
- Verified `pedro_notes/concepts/repros/typedesc-callback/repro.nim`,
  `pedro_notes/concepts/repros/investigation/typedesc_forms.nim`, and the full
  `concepts` Testament category (`--targets:c`).
