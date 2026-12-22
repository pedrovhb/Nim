# Monotonic Value Contexts

## When to Reach for This

Reach for this pattern whenever recursive algorithms—tree/graph walkers,
serializers, formatters, query planners, or policy evaluators—must pass ambient
configuration (depth limits, item/byte budgets, indentation, verbosity,
extensible backend flags) down a call hierarchy, and you need:

- Pure `func` / `{.noSideEffect.}` / `{.raises: [].}` compatibility across C,
  Nim VM (`const`), JS, and multithreaded callers.
- User-defined context subtypes (`MyCtx = object of WalkCtx`) that survive
  recursive narrowing without silent object slicing or runtime assignment
  defects.
- Guarantees that recursive children can only **tighten** limits (never widen a
  parent cap or accidentally collapse an "unlimited" sentinel).

## The Naive Trap

Three common shortcuts fail in subtle ways:

1. **Global or `threadvar` context stacks.** Pushing/popping ambient state in a
   module global breaks `const` / VM execution, disqualifies `func`, risks
   leaking state across early returns or exceptions, and couples sibling
   branches.
2. **Non-generic narrowers either crash on subtypes or silently slice them.**

   ```nim
   # trap_slicing.nim
   type
     WalkCtx = object of RootObj
       depth: Natural
     RichCtx = object of WalkCtx
       tag: string

   func stepDown(ctx: WalkCtx): WalkCtx =
     # Writing `result = ctx` raises ObjectAssignmentDefect under objChecks:on
     # (and silently slices under -d:release); rebuilding `WalkCtx(...)` always
     # slices off `RichCtx.tag`.
     WalkCtx(depth: ctx.depth + 1)

   let r = RichCtx(depth: 0, tag: "audit")
   let child = stepDown(r) # returns WalkCtx: RichCtx.tag is silently sliced off!
   doAssert child.depth == 1
   doAssert not compiles(child.tag)
   ```

3. **Naive `min`/`max` breaks "unlimited" sentinels and monotonicity.** If `0`
   means "unlimited", `min(parent.maxItems, 16)` keeps `0` instead of capping at
   `16`, while `max(parent.maxItems, 4)` widens a parent's tight `2`-item budget
   up to `4`.

## The Pattern

Represent the context as an immutable `object of RootObj` with `Natural` limits,
derive child contexts through a **generic subtype-preserving narrower**
`narrowChild[C: WalkCtx]`, enforce a **monotonic sentinel-safe tighten helper**
(`0` = unlimited is the top element), and guard recursive `ref object` cycles
with a **single-hop depth check** at entry:

```nim
# monotonic_ctx.nim
type
  WalkCtx* = object of RootObj
    depth*: Natural
    maxDepth*: Natural  # 0 = unlimited; positive = absolute max depth from root
    maxItems*: Natural  # 0 = unlimited

  RichCtx* = object of WalkCtx
    tag*: string

  GraphNode* = ref object
    name*: string
    children*: seq[GraphNode]

func tightenLimit*(parentLimit, childCap: Natural): Natural {.inline.} =
  ## Monotonic meet on Natural where 0 means "unlimited" (top element).
  ## Passing 0 leaves the other limit unchanged; a tighter parent limit can
  ## never be widened by a looser child cap.
  if childCap == 0:
    parentLimit
  elif parentLimit == 0:
    childCap
  else:
    min(parentLimit, childCap)

func narrowChild*[C: WalkCtx](ctx: C; itemCap: Natural = 0;
                              absDepthCap: Natural = 0): C =
  ## Preserves concrete subtype C without slicing and strictly tightens limits.
  ## `absDepthCap` is an absolute root-relative ceiling (pass `ctx.depth + rel`
  ## if you want a relative sub-budget).
  result = ctx
  inc result.depth
  result.maxItems = tightenLimit(ctx.maxItems, itemCap)
  result.maxDepth = tightenLimit(ctx.maxDepth, absDepthCap)

func walk*[C: WalkCtx](ctx: C; n: GraphNode): string =
  if n == nil:
    return "nil"
  if ctx.maxDepth > 0 and ctx.depth >= ctx.maxDepth:
    return "<depth-cap:" & n.name & ">"
  let childCtx = narrowChild(ctx, itemCap = 2)
  let limit =
    if childCtx.maxItems > 0: min(n.children.len, int(childCtx.maxItems))
    else: n.children.len
  result = n.name & "["
  for i in 0 ..< limit:
    if i > 0: result.add(",")
    result.add(walk(childCtx, n.children[i]))
  if limit < n.children.len:
    result.add(",...")
  result.add("]")

proc runDemo(): string =
  let base = RichCtx(depth: 0, maxDepth: 2, maxItems: 0, tag: "audit")
  # Subtype field `tag` survives narrowing intact; limits stay monotonic.
  let c1 = narrowChild(base, itemCap = 4)
  let c2 = narrowChild(c1, itemCap = 10) # cannot widen 4 -> 10
  let c3 = narrowChild(c2, itemCap = 0)  # sentinel 0 cannot reset 4 -> unlimited
  doAssert c1.tag == "audit" and c2.tag == "audit" and c3.tag == "audit"
  doAssert c1.maxItems == 4 and c2.maxItems == 4 and c3.maxItems == 4
  doAssert base.depth == 0 and c3.depth == 3 # parent untouched (sibling isolation)

  # Cyclic ref-object graph terminates deterministically via single-hop depth cap.
  var a = GraphNode(name: "A")
  var b = GraphNode(name: "B")
  a.children = @[b]
  b.children = @[a]
  defer: b.children.setLen(0) # break cycle explicitly so --mm:arc does not leak
  walk(base, a) & " | tag=" & c3.tag

const vmOut = runDemo()
let rtOut = runDemo()
doAssert vmOut == rtOut
doAssert rtOut == "A[B[<depth-cap:A>]] | tag=audit"
```

## Why It Works & Key Invariants

- **Zero-allocation subtype preservation.** In
  `func narrowChild[C: WalkCtx](ctx: C): C`, `result = ctx` copies the full
  concrete subtype `C` by value. Neither the base library nor intermediate
  generic layers need to know about `RichCtx.tag`, and overloads dispatched on
  `C` (see [Open Dispatch and Dual-Generic Fallbacks](open-dispatch-and-fallbacks.md))
  continue to see the exact concrete context type at every recursion level.
- **Monotonic semilattice on `Natural`.** Restricting limits to `Natural` and
  treating `0` as the top element `⊤` ("unlimited") makes `tightenLimit(a, b)`
  genuinely associative, commutative, idempotent, and strictly non-widening
  across its entire domain: once a parent sets `maxItems = 4`, no descendant can
  raise it to `10` or reset it to `0`.
- **Single-hop depth accounting for cyclic graphs.** Checking
  `ctx.maxDepth > 0 and ctx.depth >= ctx.maxDepth` once on entry and calling
  `narrowChild(ctx)` once per recursive edge guarantees `depth` equals the exact
  edge distance from the root—even for `ref object` cycles—without
  double-counting container wrappers or mutating shared state.
- **Automatic unwinding and VM parity.** Passing `ctx` by value makes sibling
  branches independent by construction: early returns and exceptions unwind
  automatically with no `defer`/`try-finally` stack restoration, and the same
  `func` runs identically at compile time (`const`) and runtime (C and JS).

## Pitfalls & When Not to Use It

- **Using `0` as "unlimited" cannot represent a literal zero cap.** If a caller
  needs to express "allow 0 items / 0 depth", use `-1` as the unlimited sentinel
  or `Option[Natural]` instead of `0`.
- **Cyclic `ref object` graphs still need cycle collection or manual breaking.**
  A depth cap guarantees traversal termination, not memory reclamation: under
  `--mm:arc` (which has no cycle collector), break cycles explicitly (as in
  `defer: b.children.setLen(0)`) or build with `--mm:orc`.
- **Depth caps bound cycles, not DAG fan-out.** A single-hop `maxDepth` check
  does not deduplicate shared diamond nodes. If you need identity deduplication,
  pass a separate `var visited` set alongside the immutable value context
  (noting that pointer-address sets are not portable to compile-time `const`).
- **Separate immutable context from mutable accumulators.** Do not turn `ctx`
  into a `var` parameter to track a shared output buffer or cross-sibling total
  byte budget—sibling-to-sibling state belongs in an explicit `var` accumulator
  parameter.
- **Keep value contexts small.** Copying a handful of scalars/flags per hop is
  negligible; if a context needs large lookup tables, embed a read-only `ref`
  handle inside the value context so `result = ctx` stays cheap while preserving
  subtype value semantics.
