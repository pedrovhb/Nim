# Expression concept binding failures in three different phases

The original reports grouped several failures around associated types and callback helpers. The reductions show three independent mechanisms. All persist on both tested revisions.

## 1. Explicit concrete associated parameters become nested typedescs

**Status:** **FIXED** on `pedro/devel` in commit `1eda719d32` (see [`pedro_notes/defects/concept-explicit-generic-param.md`](../defects/concept-explicit-generic-param.md) and `tests/concepts/tconcept_explicit_generic_param.nim`). Concrete generic concept arguments now bind directly as `skType` without an extra `makeTypeDesc` wrapper, unlocking `seq[int] is HasSeq[int]`, named aliases `Fixed = HasSeq[int]`, nested containers, and partial explicit generic concept arguments. Original diagnosis preserved below:

Original: [shared-binding/repro.nim](repros/shared-binding/repro.nim). Minimal matrix: [binding_matrix.nim](repros/investigation/binding_matrix.nim).

```nim
type HasSeq[Item] = concept x
  x is seq[Item]

static:
  echo seq[int] is HasSeq[int]  # false
  echo seq[int] is HasSeq       # true
```

The matrix further distinguishes plain `x is Item` and object-field `x.item is Item`, which accept explicit int, from nested `seq[Item]`, which does not. A named alias `Fixed = HasSeq[int]` also fails.

[binding_type_dump.nim](repros/investigation/binding_type_dump.nim) intentionally emits a macro diagnostic from inside a forced explicit match. The requested RHS type is:

```text
typeDesc[
  seq[
    typeDesc[int]
  ]
]
```

The outer typedesc describes the type expression, as expected. The inner typedesc is the problem: the concept constructs `seq[typedesc[int]]` instead of `seq[int]`.

### Source and proposed direction

`compiler/sigmatch.nim::matchUserTypeClass` injects generic concept parameters into its temporary scope. For concrete types it creates an `skType` symbol whose `typ` is `makeTypeDesc(c, typ)`; for unresolved/metatypes it uses a `tyInferred` wrapper. The concrete typedesc then survives inside generic container construction. Bare `is Item` has additional type-expression normalization, explaining why the plain case works while the nested case fails.

The receiving side makes this explicit: `compiler/semtypes.nim::semTypeNode` returns `s.typ` for an `skType` in both its identifier and symbol branches. The identifier branch unwraps a typedesc-valued `skParam`, but not an `skType`; the symbol branch likewise deliberately preserves an `skType`'s own type. Thus the injected `skType` carrying `typedesc[int]` is interpreted literally when building `seq[Item]`. This source bridge and the macro dump independently support the representation diagnosis.

Inspect how `skType` symbols are represented at the semantic type-node boundary; align this injected symbol with ordinary concrete type aliases. A blanket rule to strip typedesc anywhere would be wrong: `typedesc[T]` is itself a valid type and explicit typedesc parameters must remain distinguishable.

Regression scope should cover arrays, tuples, options/user generic containers, nested containers, an actual associated type that is itself typedesc, explicit and inferred arguments, partial explicit arguments, repeated parameters, and direct/named concept parameters. Preserve the inferred control that rejects mixed int/string fields. This is a narrow representation repair candidate, distinct from bind-once lifetime and named-constraint inference.

## 2. Explicit generic callees lose concept-local names

**Status:** **FIXED** on `pedro/devel` in commit `7c0e34c301` (see [`pedro_notes/defects/concept-explicit-generic-callee.md`](../defects/concept-explicit-generic-callee.md) and `tests/concepts/tconcept_explicit_generic_callee.nim`). `compiler/semgnrc.nim::semGenericStmt` now binds concept-local type/expression arguments inside `nkBracketExpr` callees (`helper[T](act)`, `helper[typeof(x)](act)`, static generic args, and indexed concept variables `x[0](1)`) while preserving deferred lookup for unresolved routine heads. Original diagnosis preserved below:

Original: [typedesc-callback/repro.nim](repros/typedesc-callback/repro.nim). Forced diagnostic: [typedesc_forced.nim](repros/investigation/typedesc_forced.nim). Reduced forms: [typedesc_forms.nim](repros/investigation/typedesc_forms.nim).

```nim
proc helper[T](operation: proc(x: T): int {.nimcall, raises: [].}) = discard

type NoRaise = concept type T
  helper[T](act)
```

A forced use reports **undeclared identifier T** before it can resolve the callback. The same pattern using `helper[type(x)]` also fails. A helper with an ordinary `typedesc[T]` argument, called as `helperArg(T, act)`, succeeds. Direct helper calls with the concrete type outside the concept succeed, as do the original procedure-type assignment controls.

### Source chain

`compiler/semtypes.nim::semTypeClass` introduces concept dummy symbols in a temporary declaration scope and invokes `semConceptBody`, then closes that scope.

`compiler/semgnrc.nim::semGenericStmt` initializes call-child traversal to index 1 in a `withinConcept` context, intentionally deferring lookup of the callable name. In the explicit generic call, the callee is a bracket expression such as `helper[T]`. If that entire callee is skipped, its nested type expression is skipped too: the local T remains an identifier instead of retaining its bound dummy symbol. Later matching checks the copied body in another scope, where that declaration-local name is absent.

`compiler/lookups.nim::qualifiedLookUp` does not handle `nkBracketExpr`, so the preliminary lookup does not replace this structured callee with a resolved symbol. The `withinConcept` traversal start therefore applies to the `helper[T]` form itself; this is not merely a hypothetical branch.

The typedesc-argument control traverses T as an ordinary argument, retaining its symbol. The source difference and the undeclared-name diagnostic support this cause without modifying the compiler.

### Fix risks and PR scope

The goal is to defer the operation's name while still binding/traversing nested type expressions in a structured callee. Do not simply force eager lookup of all concept call names: late/mixed-in operation lookup is part of the feature.

Test explicit generic callees with one/multiple/static args, `typeof(x)`, module-qualified names, overloaded proc/template/macro families, indexing operators, and names intentionally unresolved until matching. Preserve ordinary concept dispatch and normal generic pre-pass behavior outside concepts.

This deserves a standalone semantic-prepass PR. Effect tests belong here only as motivating examples; the underlying hole is more general.

## 3. A named constrained type loses the associated invocation context

**Status:** **OPEN** on `pedro/devel` (not yet fixed; distinct from #1 `1eda719d32` and #2 `7c0e34c301`). Reproduced compiler-inference failure where `proc named[Item; Input: Reader[Item]](input: var Input): Item` loses the expression-concept invocation context and reports `Reader: undeclared identifier: 'Item'`. **Workaround:** use a direct concept parameter `proc direct[Item](input: var Reader[Item]): Item`, or constrain with a concrete associated type `proc fixed[Input: Reader[int]](input: var Input): int`.

Original: [associated-parameter/repro.nim](repros/associated-parameter/repro.nim), with direct-parameter [control](repros/associated-parameter/control.nim). [associated_forms.nim](repros/investigation/associated_forms.nim) gives:

```text
direct inferred: true
named inferred: false
named explicit: false
fixed named: true
membership explicit: true
```

The important comparison is:

```nim
proc direct[Item](input: var Reader[Item]): Item
proc named[Item; Input: Reader[Item]](input: var Input): Item
proc fixed[Input: Reader[int]](input: var Input): int
```

The named generic form fails with `Reader: undeclared identifier: Item`. Explicitly supplying the named procedure's generic parameters does not cure it. A fixed `Reader[int]` constraint works; this is not a general inability to constrain an independently named input.

### Source chain

Expression concepts use `tyUserTypeClass`/`tyUserTypeClassInst`; declaration concepts use `tyConcept`. Their generic-invocation paths are not interchangeable.

- `compiler/semtypes.nim::liftParamType` has special conversion of expression-concept generic bodies/instances into `tyUserTypeClassInst` for direct parameter use.
- `compiler/sigmatch.nim::typeRel`, in the `tyGenericParam` case, matches a named parameter's constraint separately.
- In the `tyGenericInvocation` path, the fallback can recurse through the generic body rather than preserve the full expression-concept invocation.
- `matchUserTypeClass` injects associated parameter symbols only when its input is `tyUserTypeClassInst`. A bare body lacks the actual parameter context, so the retained body identifier Item is unresolved.
- Declaration-style `enterConceptMatch`/`fixConstraintBindings` explicitly preserve/export dependent bindings while keeping independent implementation types separate. They are useful invariants, not a drop-in implementation for the expression path.

A prospective repair should preserve/prepare the invocation when evaluating the expression constraint, then export only the correct inferred dependent parameters. Do not bind every use of Reader to one implementation type.

### Correctness risks and tests

Test two different concrete inputs constrained by the same `Reader[Item]`, same and conflicting item types, explicit Item, fully explicit procedure generics, fixed Reader[int], aliases, nested generic constraints, inference from another parameter, and negative matches. Verify return-type substitution after inference and diagnostics when a parameter is genuinely underdetermined.

The source-derived diagnosis is stronger than the original “maybe an inference limitation,” because the failure is loss of a name that the direct form correctly supplies. Nevertheless, generic constraint propagation has a wide blast radius; fix and test this separately from the concrete typedesc leak and callee-prepass repair.

## Relationship to bind-once reports

Do not merge these into one “concept generic inference” change. The explicit typedesc defect is a wrong type representation; the callback issue is an unprocessed callee subtree; the named constraint is invocation-context loss. The local-auto and nested-Enumerable examples instead concern how bindings persist across independent checks, discussed in [semantics-and-docs.md](semantics-and-docs.md).
