# Concept semantics, documented promises, and limitations

All original observations in this report persisted at both `6c76449e` and `a6e1c7df`. On `pedro/devel`, `NIM-DOC-CONCEPT-001` (subset specificity in `doc/manual.md`) is **FIXED** in commit `c42a620dd`; the remaining items below remain open contract/design boundaries (see [concepts/README.md](README.md) for the current status across all concept investigations).

## Receiver modes: an unmodified dummy is not immutable

Original: [expression-receiver-mode/repro.nim](repros/expression-receiver-mode/repro.nim). Additional forms: [receiver_forms.nim](repros/investigation/receiver_forms.nim).

The original name “ImmutableCall” is misleading. `compiler/semtypes.nim::semTypeClass` creates an ordinary unmodified concept dummy as `skVar`, not `skLet`. It is therefore unsurprising that `concept x; touch(x)` can call a procedure taking `var Mutable`.

An explicit `concept var x` adds a type modifier around the candidate alias. `sigmatch.prepareOperand` deliberately does not insert its ordinary implicit dereference while checking a concept. The forced diagnostic shows an argument of type `var Alias`.

The added controls show:

```text
var object->value: false
var int->value: false
var object->generic: true
var int->generic: true
```

This is not merely an immutable-versus-mutable ordinary call test. The experimental manual says both that concept expressions must compile and that specified modifiers must match. The precise intended relationship between those statements is not completely defined by the repro.

There is also a source-level normalization concern: `typeRel` strips an outer var wrapper into `a`, but its alias recursion checks `aOrig`; an alias immediately beneath var can therefore remain visible to concrete formal-type branches. The object branch additionally avoids `reduceToBase(a)` under the concept type-lowering rule. A var formal recursively compares the inner alias, and a generic formal takes another path. Those paths explain why calling a concrete value-taking operation can differ from a generic value-taking operation.

**Additional `sizeof(x)` consequence (confirmed open on `pedro/devel`):** Because `concept var x` retains the `tyVar` wrapper on `x`, `sizeof(x)` inside a `concept var x` body evaluates `sizeof(tyVar)` (target pointer size, e.g. `8` bytes on 64-bit) rather than the dereferenced candidate value's size — even after the layout-cache isolation fix (`7989659fc3`). Workaround: write `sizeof(typeof(x))` to measure the underlying candidate type, or use `concept x` when an explicit `var` dummy wrapper is not needed.

**Classification:** keep the contract question open, with a concrete normalization candidate. Do not call the result either a proven bug or an unequivocally intentional rejection. Before patching, ask whether `concept var x` means an exact modifier-sensitive signature constraint or an ordinary mutable-expression witness. Whichever rule is chosen, test concrete/generic implementations, object/scalar arguments, `var` returns and writable use, explicit `type` dummies, ref/ptr dummies, `sizeof(x)` vs `sizeof(typeof(x))`, and overload choice.

A documentation clarification about ordinary dummies being variables can proceed independently.

## Bind-once relationships do not survive all independent is checks

Originals: [shared-binding/nested.nim](repros/shared-binding/nested.nim) and [local_auto.nim](repros/shared-binding/local_auto.nim). Control: [binding_plain.nim](repros/investigation/binding_plain.nim).

An explicitly declared generic Item inferred from two `seq[Item]` fields correctly rejects the mixed int/string case. In contrast:

```nim
type PairCompatible = concept pair
  type Item = auto
  pair.left is seq[Item]
  pair.right is seq[Item]
```

accepts both the homogeneous and heterogeneous pair. Two independent uses of a bare `Enumerable` concept also accept different element types, both with and without `distinct`.

The control explicitly derives `Item = typeof(pair.left[0])`, or compares `typeof(left) is typeof(right)`; those forms reject the mixed pair.

### Source explanation and semantic boundary

`semexprs.isOpImpl` creates a fresh `TCandidate` for each `is` expression. Ordinary type-class bindings stored in that candidate are not automatically shared with the next `is`. `sigmatch.matchUserTypeClass` wraps explicitly declared unresolved concept parameters in `tyInferred`; the inferred-type representation can carry a previously inferred value across the body. A local alias to `auto` is not automatically the same persistent inferred slot.

Bare nested concept use also constructs/matches its own generic context. The result of one independent membership check is not made into a persistent named witness for the second.

The experimental manual's “Generic concepts and type binding rules” describes bind-once auto types and distinguishes `distinct` bind-many types. Its examples primarily use values/type placeholders in operation signatures; the observed membership forms are broader than the implemented binding persistence. Source and executions establish the mismatch in these cases, but not a full replacement specification.

A change should explicitly decide whether bindings are lexical concept-body variables, per-call inference variables, or per-membership-test variables. Sharing one mutable global candidate table would risk leaking speculative/failed matches, coupling separate inputs, and destroying the meaning of `distinct`. Preserve legitimate independent uses and overloaded backtracking behavior.

Suggested scope: one documented bind-once semantics discussion with local-auto and nested concept repros, followed by a narrowly scoped implementation PR if required. Keep it separate from the explicit-concrete typedesc defect.

## Expression refinement matches membership but does not rank these overloads

Original: [refinement-overload/repro.nim](repros/refinement-overload/repro.nim). Added [refinement_forms.nim](repros/investigation/refinement_forms.nim) compares an explicit `x is HasLength` refinement with `concept x of HasLength`.

All three concepts accept string. Both overload pairs remain ambiguous:

```text
matches: true / true / true
dispatch compiles: false
```

The experimental manual's “Concept refinement” explicitly promises preference for the refined concept, including both syntactic forms. This is a reproduced documentation/implementation mismatch.

### Source considerations

`sigmatch.cmpCandidates` invokes `checkGeneric`, which compares formal types using `typeRel` in both directions, then uses `complexDisambiguation`/`sumGeneric`. Declaration concepts have a separate `conceptsMatch` structural subset mechanism. Expression concepts use `matchUserTypeClass` to semantically check bodies; no corresponding reliable explicit-refinement precedence follows through this comparison for the tested cases. Declaration-body counting in `sumGeneric` does not supply a semantic ordering for arbitrary expression predicates.

Do not “fix” this by preferring the concept with more source statements. Extra statements need not imply a smaller accepted set. Nor should overload resolution attempt arbitrary logical implication between Nim programs.

A coherent implementation target is explicit refinement edges: direct self membership or declared `of`, with a defined transitive/acyclic relation. Correctness questions include diamonds, cycles, generic arguments, mutually refining equivalents, disjunction/negation, unrelated concepts, and declaration/expression mixing. Unrelated equally good overloads must remain ambiguous.

Suggested upstream split: report the broken advertised rule with these reductions; determine whether the supported contract should be restored or the experimental documentation narrowed. It is broader than the subset-text typo below.

## Inline genericHead composition is a general type-expression limitation

Originals: [generic-constructor/repro.nim](repros/generic-constructor/repro.nim) and [control](repros/generic-constructor/control.nim). Reduced outside-concept control: [generic_head_outside.nim](repros/investigation/generic_head_outside.nim).

- Default `stripGenericParams(Box[int])[string]`: succeeds.
- `-d:inlineHead`, `genericHead(Box[int])[string]`: rejects with `no generic parameters allowed for AnonType`.
- `-d:namedHead`, first `type Head = genericHead(Box[int])`, then `Head[string]`: succeeds.

This is not caused by concept inference. `lib/pure/typetraits.nim::genericHead` already includes the inline form under a disabled `when false` example with a comment that it does not work yet.

`compiler/semmagic.nim::evalTypeTrait` returns different node/type representations: `genericHead` calls `getTypeDescNode`, which wraps the generic body in a typedesc node, while `stripGenericParams` returns the uninstantiated type directly as `nkType`. Naming the head passes it through type-declaration normalization. The inline bracket path encounters an anonymous typedesc-shaped type instead of a directly applicable generic constructor.

A repair should normalize appropriate type-valued expressions before generic application while preserving genuine typedesc values, non-generic errors, and built-in generic distinctions. Tests belong with typetraits/type expressions, plus the matrix concept as an integration case. It can be a separate small compiler PR; a documentation clarification may suffice if support is intentionally deferred.

### Existing upstream reports

The coordinator fetched GitHub issue bodies, states, and comments on 2026-11-10; those records were also read during this investigation from `../upstream/.build/related_issue_details.json`.

- [#5650](https://github.com/nim-lang/Nim/issues/5650) remains open for the historical Functor manual example. Its example already names `MatchedGenericType = genericHead(...)` before applying it, and its comments discuss both implementation failures and the example's higher-kinded semantics. It is related context, **not an established duplicate** of our inline-head failure: our named-head control succeeds.
- [#16835](https://github.com/nim-lang/Nim/issues/16835) is closed and repeats that named-head Functor example; the coordinator identified its duplicate disposition. It should not be used as proof that this inline-composition defect was fixed.
- [#10143](https://github.com/nim-lang/Nim/issues/10143) remains open for printing generic-head/stripped built-in sequence types and an internal error. That is another type-expression boundary, but neither the operation nor failure mode matches our reduction.

Link these as related when reporting the minimal inline/named comparison. Do not combine the small constructor-application question with the full Functor expressiveness debate.

## Matching does not freeze the chosen operation for the generic body

The previous [background report](../../../nim_agent_guides/defects/language/concepts/matching-and-body-selection.md) did not contain a standalone executable. This investigation now provides [matching_body.nim](repros/investigation/matching_body.nim):

```nim
proc read(x: Reader; index: int): int
proc read(x: Reader; index: SomeInteger): string
type StringReader = concept
  proc read(x: Self; index: int): string
```

Observed on both revisions:

```text
declaration: true
expression: false
body compiles: false
```

With `-d:forceBody`, a consumer returning `x.read(0)` as string fails because the concrete body call picks the int result. `concepts.matchSyms` finds some compatible declaration for the requirement; subsequent ordinary overload resolution prefers the exact int overload. The successful declaration witness is not stored as a dictionary and substituted into all consumer calls.

**Classification:** a real, reproduced limitation, not by itself an adjudicated compiler defect. It is also why a matching concept does not prove all consumer code type-checks. An expression requirement tests the exact call and rejects this particular implementation earlier.

Freezing operation witnesses, checking generic bodies at definition time, or making result requirements affect all later overload resolution would be language/compiler design work with substantial compatibility and code-generation implications. Do not bundle it into a bug fix for missing effects or modes.

## Requirement matching does not backtrack over the whole contract

The previous matching-order note also lacked a retained standalone reduction. [matching_order.nim](repros/investigation/matching_order.nim) now reproduces it:

```text
inferred protocol: false
explicit string: true
```

With `-d:noIntRead` (remove only the competing int-returning reader):

```text
inferred protocol: true
explicit string: true
```

`concepts.matchSyms` stops at the first successful `matchSym`. Its inferred Item is then used for the next requirement. The body traversal does not revisit the first operation when a later operation fails.

This is a search-strategy limitation. Global backtracking could add exponential work, order-sensitive diagnostics, and binding-rollback complexity; the solver also needs a policy if several complete assignments work. Prefer explicit associated types/coherent operation families for users unless upstream deliberately expands the search semantics. Regression work for unrelated fixes should ensure existing successful explicit bindings keep working.

## NIM-DOC-CONCEPT-001: subset specificity is reversed in the manual (**FIXED** in `c42a620dd`)

[subset_order.nim](repros/subset_order.nim) prints `SizedReadable`: the declaration concept requiring both read and len wins over read alone.

`doc/manual.md`, “Concept subset matching”, defines C1 as accepting a strict subset of C2's implementations, then assigns greater specificity to C2. The set relationship implies C1 is narrower. `concepts.conceptsMatch` and the declaration formal-type comparison agree with the observed narrower-contract preference.

This is a focused documentation correction. Keep it separate from the expression-refinement implementation issue: they concern two concept mechanisms and different failures. A short terminology/example correction with the executable control is enough; no compiler patch is indicated.

## Evidence references and scope

Primary local source is the requested checkout at `a6e1c7df`: `compiler/{concepts,sigmatch,semtypes,semexprs,semgnrc,semmagic}.nim`, `lib/pure/typetraits.nim`, and the Concepts sections of both manuals. Existing tests inspected include `tests/concepts/{tmatrixconcept,tusertypeclasses,tmodifiersinplace,tconceptsv2}.nim`. The declaration redesign context is [nim-lang/RFCs #168](https://github.com/nim-lang/RFCs/issues/168), inspected 2026-11-10. Proposed semantics/fixes above are recommendations, not statements of upstream acceptance.
