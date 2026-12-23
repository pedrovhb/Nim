# Open Dispatch and Dual-Generic Fallbacks

## When to Reach for This

Reach for this pattern when designing an extensible operation parameterized by
**two independent open axes**—for example `(Context, DomainType)` in
serialization, formatting, validation, policy evaluation, or protocol codecs—and
you want all of the following at once:

- Downstream modules can add new domain types **or** new contexts without
  editing core modules or maintaining global registries / string tags.
- Call sites import the core entry point and only the concrete types they
  instantiate; overloads attached to those types are discovered automatically
  without `mixin` boilerplate or dummy placeholder procs.
- A generic structural fallback (e.g., walking object fields) handles unknown
  types while yielding cleanly to concrete, single-axis, and
  concept-constrained specializations—and re-entering full dispatch for nested
  fields.

## The Naive Trap

Two subtle traps break open dispatch in Nim if you reach for the obvious shapes:

1. **Single-generic fallbacks shadow inheritance overloads.**
   Suppose a backend defines a base-class handler and a catch-all fallback on
   the same concrete context:

   ```nim
   # trap_shadowing.nim
   type
     CtxBase = object of RootObj
     JsonCtx = object of CtxBase
     Node = object of RootObj
     Leaf = object of Node

   proc encode(ctx: JsonCtx; x: Node): string = "json-node"
   proc encode[T](ctx: JsonCtx; x: T): string = "fallback"

   doAssert encode(JsonCtx(), Leaf()) == "fallback" # shadows JsonCtx + Node!
   ```

   Because Nim's overload comparator (`cmpCandidates` in `compiler/sigmatch.nim`)
   checks `exactMatches` first and then `genericMatches` **before**
   `subtypeMatches`, `(JsonCtx, T)` (`exact=1, generic=1, subtype=0`) beats
   `(JsonCtx, Node)` (`exact=1, generic=0, subtype=1`) whenever `x` is a subtype
   `Leaf <: Node`.

2. **Old-style expression concepts (`concept x`) do not seed zero-in-scope
   type-bound calls.**
   With `--experimental:typeBoundOps`, declaration concepts (`concept` with
   `proc` signatures) consult type-bound operations on `Self` and seed calls
   inside constrained generics even when zero overloads are in scope. An
   expression concept (`concept x`) cannot resolve an unimported `label(x)` in a
   core module unless a dummy overload or `mixin` is present.

## The Pattern

Enable `{.experimental: "typeBoundOps".}`, make the structural fallback
**dual-generic** (`[C: CtxBase; T](ctx: C; x: T)`), use **declaration
concepts** (including `concept of A, B` inheritance) for traits that must span
both open hierarchies, and have the fallback recurse through the public entry
point `encode(ctx, v)`:

```nim
# core_codec.nim
{.experimental: "typeBoundOps".}

type
  CtxBase* = object of RootObj
  Node* = object of RootObj
    id*: string
  Labeled* = concept
    ## Minimum trait for named items.
    proc label(x: Self): string
  Tagged* = concept of Labeled
    ## Refined trait extending Labeled with numeric priority.
    proc priority(x: Self): int

# Tier 4 (lowest): dual-generic structural fallback re-entering public dispatch.
proc encode*[C: CtxBase; T](ctx: C; x: T): string =
  when T is object or T is tuple:
    result = "{"
    var first = true
    for k, v in fieldPairs(x):
      if not first: result.add(",")
      first = false
      result.add(k & "=" & encode(ctx, v))
    result.add("}")
  else:
    $x

# Tier 3: declaration-concept tiers (narrower derived concept beats base concept).
proc encode*[C: CtxBase; T: Labeled](ctx: C; x: T): string =
  "labeled:" & label(x)

proc encode*[C: CtxBase; T: Tagged](ctx: C; x: T): string =
  "tagged:" & label(x) & "#" & $priority(x)
```

Separate backend and domain modules attach overloads to their own nominal types
without knowing about each other:

```nim
# json_ctx.nim
import core_codec

type JsonCtx* = object of CtxBase

# Tier 2: concrete context + base class (exact=1, beats dual-generic fallback).
proc encode*(ctx: JsonCtx; x: Node): string =
  "json-node:" & x.id
```

```nim
# domain_types.nim
import core_codec

type
  Leaf* = object of Node
    val*: int
  Tag* = object
    name*: string
  PriorityTag* = object
    name*: string
    rank*: int
  Envelope* = object
    leaf*: Leaf
    tag*: Tag
    ptag*: PriorityTag
    count*: int

proc label*(x: Tag): string = x.name
proc label*(x: PriorityTag): string = x.name
proc priority*(x: PriorityTag): int = x.rank
```

The caller imports `core_codec` (bringing `core_codec.encode` into scope to seed
overload matching) and **only the types** from `json_ctx` and `domain_types`—no
`json_ctx.encode`, `domain_types.label`, or `domain_types.priority` symbols are
in scope—yet both prefix and UFCS calls resolve all four tiers identically across
C, VM, and JS:

```nim
# main.nim
{.experimental: "typeBoundOps".}
import core_codec
from json_ctx import JsonCtx
from domain_types import Leaf, Tag, PriorityTag, Envelope

proc run(): string =
  let c = JsonCtx()
  let e = Envelope(
    leaf: Leaf(id: "n1", val: 7),
    tag: Tag(name: "ok"),
    ptag: PriorityTag(name: "hot", rank: 1),
    count: 3,
  )
  doAssert encode(c, e) == c.encode(e)
  encode(c, e)

const vmOut = run()
let rtOut = run()
doAssert vmOut == rtOut
doAssert rtOut == "{leaf=json-node:n1,tag=labeled:ok,ptag=tagged:hot#1,count=3}"
```

## Why It Works & Key Invariants

- **Overload specificity under `cmpCandidates`.** Because the fallback
  parameterizes *both* `C: CtxBase` and `T`, its `exactMatches` is `0`
  (`genericMatches = 2`), yielding to more specific tiers on `(JsonCtx, Leaf)`:
  1. Exact `(JsonCtx, Leaf)`: `exact = 2`.
  2. One exact axis—`(JsonCtx, Node)` (`exact=1, subtype=1`) or
     `[C: CtxBase](C, Leaf)` (`exact=1, generic=1`): both beat the dual-generic
     fallback (`exact=0`). Note that if *both* Tier-2 shapes exist for the same
     `(JsonCtx, Leaf)`, they do not tie—`[C: CtxBase](C, Leaf)` wins on
     `genericMatches (1 > 0)`.
  3. Declaration concepts `[C: CtxBase; T: Tagged]` > `[C: CtxBase; T: Labeled]`:
     `exact=0, generic=2`, beating unconstrained `[C: CtxBase; T]` via
     `checkGeneric` and ordered against each other by flattened concept
     subsetting.
  4. Dual-generic structural fallback `[C: CtxBase; T]`: catches remaining types
     and recurses into `encode(ctx, v)` so nested fields re-enter tiers 1–4.
- **Entry-point seeding invariant.** Outside a declaration concept constraint or
  `mixin`, overload matching only begins when at least one overload of the
  callee name (`core_codec.encode`) is in scope; otherwise both prefix and UFCS
  calls fail consistently (see
  [`../manual_experimental.md`](../manual_experimental.md), *Type-bound
  overloads*).
- **Two-sided attachment and nominal roots.** Under `typeBoundOps`, an exported
  top-level routine attaches to the nominal root of every non-defaulted
  parameter whose unwrapped root is declared in that same module—including
  `var`/`sink`/`lent`/`typedesc`, `ref`/`ptr` to a named nominal type, and
  generic constraints such as `C: CtxBase`. Lookup walks `object` inheritance
  (`baseClass`), stops at `distinct` types (each `distinct` type is its own
  nominal root), and preserves the same-module orphan rule.
- **Single-overload generic openness and concept seeding.** Unqualified calls
  inside generics stay open to `typeBoundOps` in both `op(a, b)` and `a.op(b)`
  form even when only one overload is in scope at generic definition time,
  without leaking caller-scope overloads (`bind op` and `modA.op(...)` stay
  strictly closed). Inside a declaration-concept-constrained generic, calls to
  concept-declared routines work with zero overloads in scope.

## Pitfalls & When Not to Use It

- **Double-subtype handlers still lose to the dual-generic fallback.** On
  `(PrettyJsonCtx, Leaf)` where `PrettyJsonCtx <: JsonCtx` and `Leaf <: Node`,
  both `(JsonCtx, Node)` (`exact=0, subtype=2`) and `[C: CtxBase; T: Node]`
  (`exact=0, generic=1, subtype=1`) lose to `[C: CtxBase; T]` (`exact=0,
  generic=2`) because `genericMatches` outranks `subtypeMatches`. When a handler
  must span *both* an open context hierarchy and an open domain hierarchy,
  express the domain capability as a **declaration `concept`**
  (`[C: CtxBase; T: NodeLike]`), which scores `generic=2` and wins via
  `checkGeneric`.
- **Declare base generic concepts before derived generic concepts.** On this
  fork (see
  [`../../pedro_notes/defects/concept-decl-inherit-doc.md`](../../pedro_notes/defects/concept-decl-inherit-doc.md),
  [`../../pedro_notes/defects/concept-subset-specificity.md`](../../pedro_notes/defects/concept-subset-specificity.md),
  and
  [`../../pedro_notes/defects/concept-decl-contracts.md`](../../pedro_notes/defects/concept-decl-contracts.md)),
  `concept of A, B` inheritance flattens parent signatures cleanly (including
  diamonds) and strips `##` doc comments inside declaration `concept` blocks
  while preserving them for `nim doc`. However, forward-ordered generic-on-generic
  inheritance (`Derived[T] = concept of Base[T]` written above `Base[T]`) still
  depends on forward generic scoping; define base generic concepts first.
- **Beware accidental local shadow imports.** On an otherwise tied overload
  match, local or directly imported symbols outrank type-bound symbols
  (`calleeScope`). Prefer selective `from m import MyType` imports when testing
  that type-bound resolution actually works.
- **When not to use it:** For a small, closed union of variants known upfront,
  use a `case` object. For types loaded dynamically at runtime behind an opaque
  base pointer or stored in heterogeneous containers, pair it with
  [VTable Erasure over `typeBoundOps`](vtable-erasure-over-typeboundops.md).
