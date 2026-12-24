discard """
  action: "run"
  targets: "c js"
"""

{.experimental: "typeBoundOps".}

import mdefined_hook_lib, mdefined_hook_user

# ---------------------------------------------------------------------------
# 1. Local hooks: concrete, var/sink, generic container, concept-constrained,
#    typedesc, object inheritance, distinct & numeric non-conversion
# ---------------------------------------------------------------------------
block:
  type
    CustomLayer = object
      a, b: float

    PlainLayer = object
      a, b: float

    MutLayer = object
      x: int

    SinkLayer = object
      x: int

    Box[A] = object
      val: A

    BaseNode = object of RootObj
      id: int

    SubNode = object of BaseNode
      extra: int

    MyDistinctInt = distinct int

    Measurable = concept
      proc measure(x: Self): int

    Ruler = object
      cm: int

  proc measure(x: Ruler): int = x.cm

  proc myFlatten(x: CustomLayer; leaves: var seq[float]) =
    leaves.add x.b
    leaves.add x.a

  proc myMutHook(x: var MutLayer) =
    inc x.x

  proc mySinkHook(x: sink SinkLayer): int =
    x.x

  proc myBoxHook[A](x: Box[A]): A =
    x.val

  proc myConceptHook[T: Measurable](x: T): int =
    x.measure()

  proc myTypeDescHook(T: typedesc[CustomLayer]): string =
    "CustomLayer"

  proc myBaseHook(x: BaseNode): int =
    x.id

  proc myInt64Hook(x: int64): int64 =
    x

  static:
    # Basic match / non-match
    doAssert definedHook(CustomLayer, myFlatten)
    doAssert not definedHook(PlainLayer, myFlatten)
    doAssert not definedHook(PlainLayer, totallyUndeclaredHookName)

    # Parameter passing modes (`var`, `sink`)
    doAssert definedHook(MutLayer, myMutHook)
    doAssert not definedHook(PlainLayer, myMutHook)
    doAssert definedHook(SinkLayer, mySinkHook)
    doAssert not definedHook(PlainLayer, mySinkHook)

    # Generic container hook
    doAssert definedHook(Box[int], myBoxHook)
    doAssert definedHook(Box[string], myBoxHook)
    doAssert not definedHook(PlainLayer, myBoxHook)

    # Concept-constrained hook
    doAssert definedHook(Ruler, myConceptHook)
    doAssert not definedHook(PlainLayer, myConceptHook)

    # typedesc-first hook
    doAssert definedHook(typedesc[CustomLayer], myTypeDescHook)
    doAssert not definedHook(typedesc[PlainLayer], myTypeDescHook)
    doAssert not definedHook(CustomLayer, myTypeDescHook)

    # Object subtype matches base hook
    doAssert definedHook(BaseNode, myBaseHook)
    doAssert definedHook(SubNode, myBaseHook)

    # Strictness: distinct and implicit numeric widening must NOT falsely match
    doAssert not definedHook(MyDistinctInt, myInt64Hook)
    doAssert not definedHook(int32, myInt64Hook)
    doAssert definedHook(int64, myInt64Hook)

    # Qualified module.hook lookup
    doAssert definedHook(CrossModLayer, mdefined_hook_user.customTreeFlatten)
    doAssert not definedHook(PlainLayer, mdefined_hook_user.customTreeFlatten)

  # Value expression as first argument also works
  let cl = CustomLayer(a: 1.0, b: 2.0)
  let pl = PlainLayer(a: 1.0, b: 2.0)
  static:
    doAssert definedHook(cl, myFlatten)
    doAssert not definedHook(pl, myFlatten)

# ---------------------------------------------------------------------------
# 2. Anti-silent-fallback: broken hook body or mismatched secondary parameter
#    MUST return `true` from `definedHook` so calling it produces a real
#    compile error instead of falling back to generic reflection!
# ---------------------------------------------------------------------------
block:
  type
    GoodLayer = object
      w, b: float

    BrokenBodyLayer = object
      w, b: float

    WrongArgLayer = object
      w, b: float

    BrokenTplLayer = object
      w: float

    FallbackLayer = object
      w, b: float

  proc localFlatten(x: GoodLayer; leaves: var seq[float]) =
    leaves.add x.b
    leaves.add x.w

  proc localFlatten[L](x: BrokenBodyLayer; leaves: var seq[L]) =
    # Typo inside generic hook body
    leaves.add x.doesNotExistAtAll

  proc localFlatten(x: WrongArgLayer; leaves: var seq[int]) =
    # Wrong secondary parameter type (expects seq[int], caller passes seq[float])
    leaves.add int(x.w)

  template localFlatten(x: BrokenTplLayer; leaves: untyped) =
    undeclaredIdentifierInsideTemplate(x, leaves)

  proc dispatchFlatten[T, L](x: T; leaves: var seq[L]) =
    when T is L:
      leaves.add x
    elif definedHook(T, localFlatten):
      localFlatten(x, leaves)
    elif T is object:
      for _, v in fieldPairs(x):
        dispatchFlatten[typeof(v), L](v, leaves)

  var lsGood: seq[float] = @[]
  dispatchFlatten(GoodLayer(w: 1.0, b: 2.0), lsGood)
  doAssert lsGood == @[2.0, 1.0]

  var lsFallback: seq[float] = @[]
  dispatchFlatten(FallbackLayer(w: 1.0, b: 2.0), lsFallback)
  doAssert lsFallback == @[1.0, 2.0]

  static:
    # Verify the silent-fallback trap is solved for all three failure modes:
    # 1) Generic body typo
    doAssert definedHook(BrokenBodyLayer, localFlatten)
    doAssert not compiles((block:
      var ls: seq[float] = @[]
      dispatchFlatten(BrokenBodyLayer(w: 1.0, b: 2.0), ls)))

    # 2) Secondary argument type mismatch
    doAssert definedHook(WrongArgLayer, localFlatten)
    doAssert not compiles((block:
      var ls: seq[float] = @[]
      dispatchFlatten(WrongArgLayer(w: 1.0, b: 2.0), ls)))

    # 3) Typed-receiver template body typo
    doAssert definedHook(BrokenTplLayer, localFlatten)
    doAssert not compiles((block:
      var ls: seq[float] = @[]
      dispatchFlatten(BrokenTplLayer(w: 1.0), ls)))

# ---------------------------------------------------------------------------
# 3. Cross-module typeBoundOps integration (pytree pattern without `mixin`)
# ---------------------------------------------------------------------------
block:
  type LocalPlain = object
    x, y: float

  var lsCross: seq[float] = @[]
  treeFlattenLib(CrossModLayer(w: 10.0, b: 20.0), lsCross)
  doAssert lsCross == @[20.0, 10.0]

  var lsLocal: seq[float] = @[]
  treeFlattenLib(LocalPlain(x: 3.0, y: 4.0), lsLocal)
  doAssert lsLocal == @[3.0, 4.0]

  static:
    # Cross-module broken hook MUST trigger a compile error instead of silently falling back!
    doAssert definedHook(CrossModBrokenLayer, customTreeFlatten)
    doAssert not compiles((block:
      var ls: seq[float] = @[]
      treeFlattenLib(CrossModBrokenLayer(w: 1.0), ls)))
