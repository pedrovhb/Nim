# NIM-GENERIC-001: static argument identity and unenforced subrange bounds

## Two findings that should be separated

The guide report described a construction/inference mismatch for
`Buffer[Size: static[Positive]]`. That behavior reproduces at both revisions, but
the investigation establishes two different issues:

1. **Argument-type preservation and inference:** `Buffer[4]` stores an `int`
   static argument; `Buffer[Positive(4)]` stores a `Positive` static argument.
   They are different instantiated types, despite identical printed names.
   Whether and where static arguments should be normalized is a language
   consistency/compatibility question as well as a compiler implementation issue.
2. **Out-of-range acceptance:** a `static[range[2..4]]` requirement accepts 1
   and 5, including in direct static parameters and explicit generic procedure
   arguments. This is a stronger, independently reproducible contract violation:
   those values do not belong to the declared range. It does not depend on
   deciding that two valid, differently typed static arguments must be identical.

The ordinary subrange contract is stated in
[`doc/manual.md`, “Subrange types” and “static[T]”](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/doc/manual.md).
Subranges restrict values; `static int` is documented as requiring a constant
integer value. The normal and explicitly converted controls below enforce those
same bounds. No source fix was attempted.

## Exact reproduction modes and observations

Use the common command in [README](README.md), selecting the indicated source and
adding the listed `-d:` switches. Every row was run with both compiler/library
pairs, and repeated with the normally installed current `bin/nim`.

### `repros/static_positive.nim`

```nim
type Buffer[Size: static[Positive]] = object
  data: array[Size, byte]

proc size[Size: static[Positive]](buffer: Buffer[Size]): int = Size
var buffer: Buffer[4]
echo size(buffer)
```

| Switch | Actual result |
| --- | --- |
| None | Normal type-mismatch rejection of inferred `size(buffer)`. |
| `-d:explicitParameter` | `size[4](buffer)` compiles and prints `4`. |
| `-d:typedConstruction` | `Buffer[Positive(4)]` supports inferred `size(buffer)`, printing `4`. |
| `-d:typeEquality` | Prints that `Buffer[4] is Buffer[Positive(4)]` is `false`; assigning the explicitly typed construction into the literal construction then fails. Both sides print as `Buffer[4]` in the diagnostic. |

The failed assignment stops compilation before the subsequent reverse
assignment, so bidirectional assignment failure is **not** claimed from this
test. The single failed direction and `is` probe are sufficient to establish the
type-identity distinction.

### `repros/static_positive_identity.nim`

A macro inspects each typedesc's `getTypeInst` tree and the static argument's
own `getTypeInst`:

```text
input: Buffer[4]
static argument type: int
input: Buffer[Positive(4)]
static argument type: Positive
```

Both outer trees contain the same-looking `IntLit 4`, explaining why a value-only
diagnostic conceals the distinction. `-d:zeroValue` accepts `Buffer[0]` despite
`Positive` excluding zero. `-d:negativeValue` accepts `Marker[-1]` where
`Marker[Value: static[Positive]]` has a plain byte field; the latter deliberately
removes array-size semantics from the test.

### `repros/static_range_boundaries.nim`

This uses a custom `Small = range[2..4]` and an otherwise trivial
`Marker[Value: static[Small]]` object:

| Switch / form | Actual result |
| --- | --- |
| None: `Marker[5]` | Accepted above the upper bound. |
| `-d:lowerBound`: `Marker[1]` | Accepted below the lower bound. |
| `-d:staticParameter`: `consume(value: static[Small]); consume(5)` | Compiles and prints `5`. |
| `-d:explicitProcGeneric`: `consume[Value: static[Small]](); consume[5]()` | Compiles and prints `5`. |
| `-d:normalParameter`: `consume(value: Small); consume(5)` | Correctly rejects an invalid conversion. |
| `-d:explicitConversion`: `Marker[Small(5)]` | Correctly rejects an invalid conversion. |
| `-d:validLowerBound`: `Marker[2]` | Accepted. |
| `-d:validUpperBound`: `Marker[4]` | Accepted. |

These probes run with default compiler/runtime checks, not a danger build of the
client program. Only integer subranges were executed; enum, floating-point and
generic-computed subranges remain proposed regression coverage.

## Source explanation

The relevant code is unchanged between the two revisions. The source path at
the requested revision is:

1. In
   [`compiler/sigmatch.nim`, `paramTypesMatchAux`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/sigmatch.nim),
   an actual argument for a static-containing formal is constant-folded. The
   resulting `tyStatic` wraps `evaluated.typ`, the actual expression type. For
   the literal this is an integer type, not the formal `Positive`/`Small` range.
2. `typeRel` strips the actual's `tyStatic` modifier while comparing its base.
   Its formal-`tyStatic` branch compares the formal base against that actual
   base. `tyRange` versus its underlying integer type produces `isIntConv`; that
   branch checks type convertibility, not the particular constant's membership.
3. When the relation is not `isNone`, the static branch binds the formal to
   `aOrig`, preserving the actual static type. `implicitConv` uses
   `getInstantiatedType` for a generic formal, which retrieves that binding.
   The static constraint has therefore not become a checked conversion to the
   formal range merely because the relation was convertible.
4. [`compiler/semtypes.nim`, `semGeneric`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/semtypes.nim)
   takes the matched call arguments' types into the generic invocation.
   [`compiler/seminst.nim`, `instGenericContainer`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/seminst.nim)
   retains those types for the constant generic symbols. The macro observation
   exposes the resulting `int`/range distinction without instrumenting compiler
   source.
5. On a later call with a whole `Buffer[4]`, generic-instance argument matching
   requires equality/generic matching rather than an integer conversion of an
   already-created instance's argument. The needed `isIntConv` relation is
   rejected. The explicitly range-typed instance avoids that mismatch.
6. [`compiler/types.nim`, `sameTypeAux`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/compiler/types.nim)
   compares a static value's expression **and** its underlying type. Equal
   integer values therefore do not make `static[int]` and `static[Positive]`
   identical.

The explicit generic-procedure path uses `matchGenericParam`, which does pass an
expected base type to `semTryConstExpr`. That is not sufficient: its executed
`Small` probe still accepts 5. `compiler/sem.nim`'s `tryConstExpr` first performs
semantic analysis and returns a constant expression when available; an expected
type argument is not itself evidence that a range check happened. An eventual
fix must exercise all three public forms rather than repair only `semGeneric`.

This is a source-supported mechanism, not an instruction-level debugger trace.
The exact point at which the correct checked conversion should be inserted
needs design and implementation work. No speculative source instrumentation or
patch was included in this round.

## Upstream overlap

The duplicate search found three directly relevant, currently open issues:

| Existing issue | Relationship to this investigation |
| --- | --- |
| [#16969, “Static ranges are not checked”](https://github.com/nim-lang/Nim/issues/16969) | Exact prior report of out-of-range values accepted by direct static procedure parameters and generic type parameters. Our small custom range, explicit-procedure-generic case and normal-conversion controls extend its evidence. |
| [#23343, “Procedure with a static range generic parameter cause type mismatch”](https://github.com/nim-lang/Nim/issues/23343) | Exact range-inference family: static integer constructions do not satisfy later static-range procedure matching. |
| [#26426, “static int64 generic parameter keeps argument type, O[4] != O[4'i64]”](https://github.com/nim-lang/Nim/issues/26426) | The same retained-argument-type and inferred-call failure for a concrete integer-width constraint, showing that normalization is broader than subranges. |

The coordinator retrieved their bodies and states through GitHub's API on
2026-11-10. Local evidence is in
`../upstream/.build/current_overlaps.json` and
`../upstream/.build/async_static_overlaps.json`. No duplicate issue should be
opened for any of these observations. Our source traces and current-revision
repros are useful additions to those existing discussions. The bounds issue
remains logically distinct from the normalization policy even though both are
already known upstream.

## Fix direction, risks and PR divisions

**A. Enforce subrange-value membership.** A narrow candidate fix should validate
the folded static value against a concrete formal subrange, rejecting constants
outside it with an ordinary user-facing diagnostic. Cover constructor arguments,
direct static parameters and explicit procedure generics. Do not infer from a
successful base-type relation that the value fits. This PR can establish a clear
contract without requiring every normalization policy to be settled first.

Correctness risks include alias/range nesting, signed/unsigned widths, enum
ranges, floating-point NaN rules, unresolved bounds inside generic bodies and
constant expressions which need VM evaluation. Avoid premature validation when
either the value or bound is still dependent; validate once concrete. Preserve
literal checks enabled in a normal build independently of runtime range-check
switches where the compiler already rejects invalid constant conversions.

**B. Decide static argument normalization.** Follow up on #26426 with the range
example and macro evidence. Normalizing a value supplied to a concrete
`static[T]` formal to `T` is a plausible design, but a broad unconditional rule
would erase useful information for `static`, `static[auto]`, type-class
constraints and dependent `static[T]` parameters. Compatibility includes
instantiation cache keys, distinct types, overload selection, generated symbol
identities and code which examines `typeof` of the static argument. Existing
tests such as `tests/statictypes/tstatictypes.nim` and
`tgenericcomputedrange.nim` demonstrate positive cases for Natural and computed
ranges which must remain working.

Do not fix inference by globally permitting `isIntConv` between generic-instance
arguments: generics are not generally covariant, and fields/layouts may depend
on their argument types. Repair the appropriate argument-normalization boundary
or introduce a carefully scoped semantic rule after upstream agreement.

**C. Diagnostics** can independently show the hidden type of static arguments
when identical rendered values otherwise produce an inexplicable mismatch.
That would improve this case even before semantic normalization is resolved,
but should not masquerade as a bounds/inference fix.

Recommended contribution structure: use #16969 for value-range enforcement,
#23343 for the static-range inference symptom, and #26426 for normalization
across concrete static base types. Link their overlapping mechanisms in any
eventual fix description. Confirm their current state before a future submission.
No issue or comment was posted during this investigation.
