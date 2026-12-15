# Explicit concrete generic arguments to expression concepts are double-wrapped in `typedesc`

## Symptom and cause

With an expression concept such as:

```nim
type HasSeq[Item] = concept x
  x is seq[Item]
```

evaluating `seq[int] is HasSeq[int]` (or using an alias `Fixed = HasSeq[int]`)
returned `false`, while inferred `seq[int] is HasSeq` returned `true`.

In `compiler/sigmatch.nim::matchUserTypeClass`, generic concept arguments are
injected into the concept matching scope as `skType` symbols. For concrete
arguments (`not typ.isMetaType`), the code set `param.typ = makeTypeDesc(c, typ)`
instead of `param.typ = typ`. Because `compiler/semtypes.nim::semTypeNode`
returns `s.typ` directly for `skType` symbols (while `semexprs.nim::semSym`
already wraps `s.typ` in `makeTypeDesc` when an `skType` is used in expression
position), constructing `seq[Item]` produced `seq[typedesc[int]]` instead of
`seq[int]`.

## Repair

In `compiler/sigmatch.nim::matchUserTypeClass`, assign `param.typ = typ` directly
for non-metatype (`not typ.isMetaType`) `skType` concept parameters, matching
ordinary concrete type symbols. Metatype arguments (`typ.isMetaType`, including
`tyTypeDesc` and generic parameters) continue to bind via `newTypeS(tyInferred, c, typ)`.

## Regression and validation

- Added `tests/concepts/tconcept_explicit_generic_param.nim` covering explicit
  and inferred `seq[Item]`, nested `seq[Option[Item]]`, `array[2, Item]`,
  `(A, B)` tuples, user generic `Box[Item]`, named concept aliases, partial
  specialization, shared multi-field parameters (and negative mixed-field
  rejection), expression-position `sizeof(Item)`, and `concept type x`.
- Rebuilt `bin/nim` (`-d:release --mm:orc`) and passed the full `concepts`
  Testament category (`bin/testament --nim:bin/nim --targets:c cat concepts`,
  0 failures).
