# `getCustomPragmaVal` silently truncates grouped custom-pragma parameters

## Symptom and cause

Declaring a multi-argument custom pragma template with grouped parameter
declarations (for example `template rangeBound*(lo, hi: int) {.pragma.}`)
causes `macros.getCustomPragmaVal` to return a single-field tuple `(lo: 0)`
instead of `(lo: 0, hi: 255)`. When grouped parameters are followed by further
parameters (for example `template mixed*(a, b: int; c: string) {.pragma.}`),
subsequent field names are bound to shifted argument positions and trailing
arguments are silently dropped.

Additionally, the single-parameter fast path checked
`p.len == 2 or (p.len == 3 and p[1].kind == nnkSym and p[1].symKind == nskType)`,
which misclassified single-argument pragmas that receive a trailing implicit
generic argument with a non-`nnkSym` value (such as `singleType(seq[int])` or
`genSingle[T](42)`), wrapping them in a 1-tuple instead of returning `p[1]`.

In `lib/core/macros.nim::getCustomPragmaVal`, the `nnkFormalParams` loop
iterated `for i in 1 ..< def.len` and read only `def[i][0]`, assuming one
identifier per `nnkIdentDefs` instead of flattening `0 ..< identDef.len - 2`.

## Repair

Flatten all formal parameter identifiers (and default expressions) across each
`nnkIdentDefs` in `p[0].getImpl[3]` (`0 ..< identDef.len - 2`). Use the flattened
parameter count (`paramNames.len == 1`) to select direct single-value return vs.
named-tuple construction, indexing positional call arguments `p[i + 1]` (with
fallback to `paramDefaults[i]` if omitted).

## Regression and validation

- Added `tests/pragmas/tcustom_pragma_grouped.nim` covering grouped parameters,
  named/reordered arguments, mixed grouped/ungrouped parameters, defaults,
  generic custom pragmas (1-arg and multi-arg), compound `typedesc` single-arg
  pragmas (`seq[int]`), type pragmas, proc pragmas, grouped `var` declarations,
  and generic object field pragmas.
- Validated with newly built `bin/nim` (`pedro/devel`) across:
  - `bin/testament --nim:bin/nim --targets:c cat pragmas` (50/50 C targets passed)
  - `bin/testament --nim:bin/nim --targets:c r tests/stdlib/tmacros.nim`
  - `bin/testament --nim:bin/nim --targets:c r tests/macros/t14511.nim`
  - `bin/testament --nim:bin/nim --targets:c r tests/macros/t20067.nim`
