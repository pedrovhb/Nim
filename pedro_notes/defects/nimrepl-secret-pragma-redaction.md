# `nimrepl` symbol introspection formats raw VM values for `{.secret.}` types and fields

## Symptom and expected behavior

`compiler/nimrepl.nim` exposes `listSymbols` and `inspectSymbol`, which render
live VM globals and constants by walking the materialized `PNode` in
`formatValueAux`. When user code annotates sensitive types or object fields with
a custom `{.secret.}` pragma (for example `template secret() {.pragma.}`),
introspection formatted the raw underlying secret values verbatim into
`ReplSymbolInfo.valueRepr`.

As defense-in-depth, `nimrepl` should check whether a formatted type or object
field carries a custom `secret` pragma and emit `"[redacted]"` instead of
formatting the raw VM `PNode` contents.

## Source-level cause

`formatValueAux` and `formatSymValue` in `compiler/nimrepl.nim` formatted all
scalar and object fields unconditionally without checking `sym.customPragmas`
or `sym.ast` pragma lists for a `secret` pragma.

## Repair

Added `pragmaNodeHasSecret`, `symHasSecretPragma`, and `typeHasSecretPragma` in
`compiler/nimrepl.nim`:
- `formatValueAux` returns `"[redacted]"` immediately when `t` or `n.typ` (or
  its underlying nominal/generic type symbol) carries a custom `secret` pragma.
- When formatting `nkObjConstr`, any field symbol carrying a `secret` pragma
  (via `fieldSym.customPragmas` or `fieldSym.ast`) or a secret-annotated field
  type renders as `fieldName: [redacted]` without traversing its value node.
- `formatSymValue` also short-circuits to `"[redacted]"` when the top-level
  symbol or its type carries a `secret` pragma.

## Validation

Extended `tests/compilerapi/tnimrepl.nim` to declare `template secret() {.pragma.}`,
an object type `ApiToken {.secret.}`, and a `Credentials` object with a
`password {.secret.}: string` field and `token: ApiToken` field, verifying via
both `inspectSymbol` and `listSymbols` that non-secret fields remain visible
while secret fields and secret-typed values emit `"[redacted]"` and never leak
raw secret strings.

Verified with:
```sh
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_test_cache tests/compilerapi/tnimrepl.nim
```

## Remaining limitations

This is defense-in-depth for `listSymbols`/`inspectSymbol` formatting; it does
not prevent script code itself from explicitly printing a field value via `echo`
unless the user type also overrides `$`.
