# VTable Erasure over `typeBoundOps`

## When to Reach for This

Reach for this pattern when you need **heterogeneous runtime collections**
(`seq[AnyWidget]`, plugin registries, heterogeneous AST/event queues) whose
elements have unrelated concrete types—plain value `object`s, `ref object`s, or
third-party `distinct` types—and you want all of the following:

- Downstream modules opt in solely via `typeBoundOps` and a declaration
  `concept`, without inheriting from a shared `RootObj` or registering callbacks
  in a global table.
- Erased values survive across **C (`--mm:arc`, `--mm:orc`), Nim VM (`const`),
  and `nim js`** with zero raw `pointer` casts or manual destructor tables.
- Static open dispatch (such as `[C: CtxBase; T]`) can still operate uniformly
  on the erased container when needed.

## The Naive Trap

Three conventional approaches to heterogeneous erasure break cross-target
portability or module decoupling:

1. **`RootObj` + `method` forces single-inheritance coupling and fails in VM
   `const`.** Requiring every item to inherit from `ref object of RootObj`
   excludes value objects and `distinct` types, and calling dynamic `method`s
   fails at compile time (`Error: cannot call method ... at compile time`):

   ```nim
   # trap_method_vm.nim (must fail with "cannot call method show at compile time")
   type
     Base = ref object of RootObj
     Sub = ref object of Base
       v: int

   method show(x: Base): int {.base.} = 0
   method show(x: Sub): int = x.v

   proc run(): int =
     let b: Base = Sub(v: 9)
     b.show()

   const v = run()
   doAssert v == 9
   ```

2. **Raw `pointer` + manual `destroyFn` tables fail in VM/`nim js`.** Storing a
   type-erased `pointer` with `alloc`/`dealloc` and casting back inside function
   pointers works only on native C targets, forfeiting compile-time `const`
   verification and JS compilation.
3. **Erasing without `typeBoundOps` breaks zero-import decoupling.** A generic
   `erase[T: Summarizable](x: T)` without `{.experimental: "typeBoundOps".}` (or
   with `bind`) cannot resolve `summary(x)` defined in another module unless the
   caller imports `summary` explicitly at the `erase` call site.

## The Pattern

Define a declaration `concept` for the capability, an erased **vtable record** of
pure closures (`AnyItem`), and a `sink`-taking generic constructor
`erase[T: Summarizable](x: sink T): AnyItem` under `typeBoundOps`. Inside `erase`,
bind `let captured = x` once (so the closures capture an immutable value without
`var` aliasing) and adapt `typeBoundOps` calls into the vtable fields:

```nim
# core_erased.nim
{.experimental: "typeBoundOps".}

type
  Summarizable* = concept
    ## Minimum trait required for heterogeneous erasure.
    proc itemTag(x: Self): string
    proc itemWeight(x: Self): int

  AnyItem* = object
    tagFn: proc (): string {.noSideEffect, raises: [].}
    weightFn: proc (): int {.noSideEffect, raises: [].}
    scaleFn: proc (factor: int): string {.noSideEffect, raises: [].}

func tag*(it: AnyItem): string {.inline, raises: [].} = it.tagFn()
func weight*(it: AnyItem): int {.inline, raises: [].} = it.weightFn()
func scaled*(it: AnyItem; factor: int): string {.inline, raises: [].} =
  it.scaleFn(factor)

proc erase*[T: Summarizable](x: sink T): AnyItem {.raises: [].} =
  ## Captures `x` inside pure closures bound to `T`'s type-bound operations.
  let captured = x
  AnyItem(
    tagFn: proc (): string {.noSideEffect, raises: [].} = itemTag(captured),
    weightFn: proc (): int {.noSideEffect, raises: [].} = itemWeight(captured),
    scaleFn: proc (factor: int): string {.noSideEffect, raises: [].} =
      itemTag(captured) & "*" & $(itemWeight(captured) * factor),
  )
```

Unrelated domain modules attach `itemTag` and `itemWeight` to arbitrary value or
`distinct` types without touching `RootObj` or registering anything:

```nim
# items_a.nim
type Metric* = object
  name*: string
  ms*: int

proc itemTag*(x: Metric): string {.noSideEffect, raises: [].} =
  "metric:" & x.name
proc itemWeight*(x: Metric): int {.noSideEffect, raises: [].} =
  x.ms
```

```nim
# items_b.nim
type Flag* = distinct int

proc itemTag*(x: Flag): string {.noSideEffect, raises: [].} =
  "flag#" & $int(x)
proc itemWeight*(x: Flag): int {.noSideEffect, raises: [].} =
  int(x) * 10
```

A consumer imports `core_erased` and **only the types** (`Metric`, `Flag`),
erases both into one `seq[AnyItem]`, and runs identically on C ARC, C ORC, VM
`const`, and JS:

```nim
# main.nim
{.experimental: "typeBoundOps".}
import core_erased
from items_a import Metric
from items_b import Flag

proc run(): string =
  let items: seq[AnyItem] = @[
    erase(Metric(name: "parse", ms: 4)),
    erase(Flag(3)),
  ]
  var total = 0
  for i, it in items:
    if i > 0: result.add(";")
    result.add(it.scaled(2))
    total += it.weight()
  result.add("|sum=" & $total)

const vmOut = run()
let rtOut = run()
doAssert vmOut == rtOut
doAssert rtOut == "metric:parse*8;flag#3*60|sum=34"
```

## Why It Works & Key Invariants

- **Concept seeding supplies the vtable bindings.** Because `erase` constrains
  `T: Summarizable` under `{.experimental: "typeBoundOps".}`, `itemTag` and
  `itemWeight` inside the closures resolve via `T`'s type-bound operations in
  `items_a` and `items_b` even though `main.nim` never imports either proc.
- **Closure environment handles lifetime uniformly.** Instead of writing manual
  `void*` + `destroy` thunks, Nim's lambda lifting packages `captured` into a
  reference-counted closure environment (`ARC`/`ORC` on C, garbage-collected
  closure on JS, and managed heap cell in Nim VM). Dropping `seq[AnyItem]`
  automatically destroys all captured `Metric` fields with zero leaks.
- **Fixed protocol boundary for open contexts.** While you cannot capture an
  unbounded open set of future static `[C: CtxBase]` generics directly inside a
  runtime closure, you *can* bridge the two worlds cleanly by defining a closed
  context interface (e.g., `CtxView` or `AnySink`) or letting `AnyItem` itself
  implement `encode(ctx: CtxBase; it: AnyItem)` via its vtable.
- **Effect safety via proc types.** Annotating the vtable slots with
  `{.noSideEffect, raises: [].}` forces every captured `typeBoundOps`
  implementation to honor the same purity/exception contract at `erase(...)`
  time.

## Pitfalls & When Not to Use It

- **Captured values must be copyable.** Taking `sink T` at the `erase` boundary
  avoids an extra caller copy, but Nim closures still lift `captured` into a
  closure environment and reject linear (`=copy {.error.}`) types. Use this
  pattern for immutable or value-copied snapshots, not linear obligations.
- **Default-initialized `AnyItem` has `nil` closure slots—avoid `{.requiresInit.}`
  on `seq`-stored vtables.** Attaching `{.requiresInit.}` to a vtable wrapper
  stored in `seq[AnyItem]` triggers `[UnsafeSetLen]` and `[UnsafeDefault]`
  warnings inside `lib/system/seqs_v2.nim` (`setLen`/`shrink`/`reset`). For
  `seq`-stored vtables, omit `{.requiresInit.}` on `AnyItem` and guard the
  dispatch entry points with explicit `isNil` checks (e.g.,
  `doAssert not it.tagFn.isNil`) instead; reserve `{.requiresInit.}` for
  non-`seq` stack/field-only wrappers.
- **Two-axis dynamic dispatch is out of reach.** A closure vtable erases *one*
  unknown type `T` behind a *known* operation signature set (`tagFn`,
  `weightFn`). If both `Context` and `Item` must be erased into runtime values
  simultaneously, project `Item` to a canonical intermediate value (see
  [Open Dispatch and Dual-Generic Fallbacks](open-dispatch-and-fallbacks.md)) or
  use an explicit capability table keyed by context kind.
- **When not to use it:** If all callers already know the concrete types at
  compile time (or can walk typed fields recursively), stay with static
  [Open Dispatch and Dual-Generic Fallbacks](open-dispatch-and-fallbacks.md)
  to avoid per-element closure allocations.
