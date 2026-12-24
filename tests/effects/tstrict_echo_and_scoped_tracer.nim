discard """
  cmd: "nim $target --hints:off -d:nimStrictEchoEffect $options $file"
  output: "strict echo and scoped tracer tests passed"
"""

## Verifies:
## 1. Strict `echo` effect tagging (`DebugIOEffect <: WriteIOEffect <: IOEffect`)
##    when enabled via `-d:nimStrictEchoEffect` or `{.experimental: "strictEchoEffect".}`:
##    - `echo` is rejected under `.forbids: [IOEffect]`, `.forbids: [WriteIOEffect]`,
##      `.forbids: [DebugIOEffect]`, and `.tags: []`, both directly and transitively
##      through higher-order callbacks (such as `tracePure`).
##    - `echo` remains permitted under `.forbids: [ReadIOEffect]`, `.tags: [DebugIOEffect]`,
##      `.tags: [WriteIOEffect]`, `.tags: [IOEffect]`, and `{.cast(tags: []).}`.
##    - `debugEcho` remains tag-free (`tags: []`) as an explicit debugging escape hatch.
## 2. Compile-time tracer escape prevention via generative phantom scope tags
##    (`template traceScopedPure`) combined with `{.noSideEffect, forbids: [IOEffect].}`,
##    plus `lent`-borrowed tracer handle escape rejection.

# ---------------------------------------------------------------------------
# Part 1: Strict `echo` effect hierarchy and `.forbids` enforcement
# ---------------------------------------------------------------------------

static:
  doAssert defined(nimStrictEchoEffect)
  doAssert defined(nimHasStrictEchoEffect)
  doAssert DebugIOEffect is WriteIOEffect
  doAssert DebugIOEffect is IOEffect
  doAssert DebugIOEffect is RootEffect
  doAssert not (DebugIOEffect is ReadIOEffect)

proc allowedUnderReadForbids() {.forbids: [ReadIOEffect].} =
  if false: echo "read-forbids ok"

proc allowedUnderDebugTag() {.tags: [DebugIOEffect].} =
  if false: echo "debug-tag ok"

proc allowedUnderWriteTag() {.tags: [WriteIOEffect].} =
  if false: echo "write-tag ok"

proc allowedUnderIOTag() {.tags: [IOEffect].} =
  if false: echo "io-tag ok"

proc allowedDebugEcho() {.forbids: [IOEffect], tags: [], noSideEffect.} =
  if false: debugEcho "debugEcho escape hatch"

proc allowedCastTags() {.forbids: [IOEffect].} =
  {.cast(tags: []).}:
    if false: echo "explicit cast override"

proc noisyHelper() =
  echo "leaked stdout"

proc pureCallbackRunner(body: proc(x: int): int {.nimcall, forbids: [IOEffect].}): int =
  body(21)

proc goodDouble(x: int): int =
  x * 2

proc badEchoDouble(x: int): int =
  noisyHelper()
  x * 2

# Negative compile-time checks via `compiles`:
static:
  doAssert not compiles((proc() {.forbids: [IOEffect].} = echo "no"))
  doAssert not compiles((proc() {.forbids: [WriteIOEffect].} = echo "no"))
  doAssert not compiles((proc() {.forbids: [DebugIOEffect].} = echo "no"))
  doAssert not compiles((proc() {.tags: [].} = echo "no"))
  doAssert not compiles((proc() {.forbids: [IOEffect].} = noisyHelper()))
  doAssert not compiles(pureCallbackRunner(badEchoDouble))
  doAssert compiles(pureCallbackRunner(goodDouble))

doAssert pureCallbackRunner(goodDouble) == 42
allowedUnderReadForbids()
allowedUnderDebugTag()
allowedUnderWriteTag()
allowedUnderIOTag()
allowedDebugEcho()
allowedCastTags()

# ---------------------------------------------------------------------------
# Part 2: Compile-time Tracer Escape Prevention (Generative Phantom Scope Tag)
# ---------------------------------------------------------------------------

type
  IrNode = object
    op: string
    lhs, rhs: int

  IrGraph = object
    name: string
    nodes: seq[IrNode]
    outId: int

  TraceBuilder = ref object
    nodes: seq[IrNode]

  ScopedVal*[Scope] = object
    ## Phantom-tagged traced value bound to a single generative `Scope` type.
    ## Zero runtime overhead: `Scope` is purely a compile-time nominal witness.
    id: int
    builder: TraceBuilder

proc add*[S](a, b: ScopedVal[S]): ScopedVal[S] {.noSideEffect.} =
  let id = a.builder.nodes.len + 1
  a.builder.nodes.add IrNode(op: "add", lhs: a.id, rhs: b.id)
  ScopedVal[S](id: id, builder: a.builder)

proc mul*[S](a, b: ScopedVal[S]): ScopedVal[S] {.noSideEffect.} =
  let id = a.builder.nodes.len + 1
  a.builder.nodes.add IrNode(op: "mul", lhs: a.id, rhs: b.id)
  ScopedVal[S](id: id, builder: a.builder)

template traceScopedPure*(graphName: string; argSym: untyped; body: untyped): IrGraph =
  ## Traces `body` under a fresh generative `TraceScope` nominal type inside a
  ## `{.noSideEffect, forbids: [IOEffect].}` inner proc.
  ## Statically rejects:
  ## - escaping `argSym` (or derived values) into outer variables (unnameable `TraceScope`),
  ## - mixing values across nested `traceScopedPure` calls (distinct nominal `TraceScope`s),
  ## - capturing values into outer mutable state/closures (`noSideEffect`),
  ## - performing `IOEffect` or strict `echo` (`DebugIOEffect <: IOEffect`).
  block:
    type TraceScope {.gensym.} = object
    let b = TraceBuilder(nodes: @[])
    let inp = ScopedVal[TraceScope](id: 0, builder: b)
    proc tracedBody(argSym: ScopedVal[TraceScope]): ScopedVal[TraceScope] {.
        nimcall, noSideEffect, forbids: [IOEffect].} =
      body
    let outVal = tracedBody(inp)
    IrGraph(name: graphName, nodes: b.nodes, outId: outVal.id)

# Positive test: valid pure scoped tracing compiles and builds exact IR graph
let g = traceScopedPure("square_plus_x", x):
  let sq = mul(x, x)
  add(sq, x)

doAssert g.name == "square_plus_x"
doAssert g.nodes.len == 2
doAssert g.nodes[0].op == "mul" and g.nodes[0].lhs == 0 and g.nodes[0].rhs == 0
doAssert g.nodes[1].op == "add" and g.nodes[1].lhs == 1 and g.nodes[1].rhs == 0
doAssert g.outId == 2

# Negative tests: all escape and effect-leak vectors are statically rejected
type OuterDummyScope = object

static:
  # 1. Direct escape to outer variable (distinct nominal scope tag)
  doAssert not compiles(block:
    var escaped: ScopedVal[OuterDummyScope]
    discard traceScopedPure("escape_var", x):
      escaped = x
      x
  )

  # 2. Cross-scope tracer mixing between nested `traceScopedPure` calls
  doAssert not compiles(block:
    discard traceScopedPure("outer", x):
      discard traceScopedPure("inner", y):
        add(x, y)
      x
  )

  # 3. Closure/global side-effect escape (blocked by `noSideEffect`)
  doAssert not compiles(block:
    var leakedClosure: proc()
    discard traceScopedPure("escape_closure", x):
      leakedClosure = proc() = discard add(x, x)
      x
  )

  # 4. Strict `echo` inside pure traced body (blocked by `forbids: [IOEffect]` + `DebugIOEffect`)
  doAssert not compiles(block:
    discard traceScopedPure("echo_leak", x):
      echo "side effect inside trace"
      x
  )

# ---------------------------------------------------------------------------
# Part 3: `lent`-scoped tracer handle prevents returning local handle
# ---------------------------------------------------------------------------

type
  LocalTraceCtx = object
    tag: int

proc borrowTag(c: LocalTraceCtx): lent int =
  c.tag

static:
  # Returning a `lent` view into a stack-local `LocalTraceCtx` is rejected:
  doAssert not compiles(block:
    proc tryEscapeLocalLent(): lent int =
      var localCtx = LocalTraceCtx(tag: 7)
      result = borrowTag(localCtx)
    discard tryEscapeLocalLent()
  )

echo "strict echo and scoped tracer tests passed"
