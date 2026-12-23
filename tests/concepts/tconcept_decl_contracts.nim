discard """
  action: "run"
"""

# Regression tests for declaration-concept signature contracts:
# - directional mode modifiers (`var`, `sink`, `lent`) in parameter & return positions
# - `sink Self` / `lent Self` command syntax inside concept declarations
# - effect & purity contracts (`raises`, `noSideEffect`, `func`, `gcsafe`, `tags`, `forbids`)
# - concept-to-concept subset ordering and overload disambiguation
# - non-leakage of generic bindings across failed overload attempts

block: # directional parameter and return modes (including `sink Self` and `lent Self`)
  type
    Token = object
      id: int
    Good = object
      v: int
    Bad = object
      v: int

  proc `=copy`(dest: var Token; src: Token) {.error: "Token cannot copy".}

  proc touch(x: var Good) = inc x.v
  proc touch(x: Bad) = discard

  proc slot(x: var Good): var int = x.v
  proc slot(x: var Bad): int = x.v

  proc borrowInt(x: Good): lent int = x.v
  proc borrowInt(x: Bad): int = x.v

  proc borrowSelf(x: Good): lent Good = x
  proc borrowSelf(x: Bad): Bad = x

  proc consumeSelf(x: sink Good) = discard
  proc consumeSelf(x: Bad) = discard

  proc takeTok(x: Good; t: sink Token) = discard
  proc takeTok(x: Bad; t: Token) = discard

  type
    TouchVar = concept
      proc touch(x: var Self)
    TouchVal = concept
      proc touch(x: Self)
    WritableSlot = concept
      proc slot(x: var Self): var int
    ReadableSlot = concept
      proc slot(x: var Self): int
    LentInt = concept
      proc borrowInt(x: Self): lent int
    ReadInt = concept
      proc borrowInt(x: Self): int
    LentSelf = concept
      proc borrowSelf(x: Self): lent Self
    SinkSelf = concept
      proc consumeSelf(x: sink Self)
    SinkTok = concept
      proc takeTok(x: Self; t: sink Token)
    ValTok = concept
      proc takeTok(x: Self; t: Token)

  static:
    doAssert Good is TouchVar
    doAssert Bad isnot TouchVar
    doAssert Good is TouchVal
    doAssert Bad is TouchVal

    doAssert Good is WritableSlot
    doAssert Bad isnot WritableSlot
    doAssert Good is ReadableSlot
    doAssert Bad is ReadableSlot

    doAssert Good is LentInt
    doAssert Bad isnot LentInt
    doAssert Good is ReadInt
    doAssert Bad is ReadInt

    doAssert Good is LentSelf
    doAssert Bad isnot LentSelf
    doAssert Good is SinkSelf
    doAssert Bad isnot SinkSelf

    doAssert Good is SinkTok
    doAssert Bad isnot SinkTok
    doAssert Good is ValTok
    doAssert Bad is ValTok

    # Concept-to-concept subset ordering respects mode contracts
    doAssert WritableSlot is ReadableSlot
    doAssert ReadableSlot isnot WritableSlot
    doAssert TouchVar is TouchVal
    doAssert TouchVal isnot TouchVar
    doAssert SinkTok is ValTok
    doAssert ValTok isnot SinkTok

  proc setSlot[T: WritableSlot](x: var T; v: int) =
    slot(x) = v

  var g = Good(v: 1)
  setSlot(g, 99)
  doAssert g.v == 99
  doAssert not compiles(block:
    var b = Bad(v: 1)
    setSlot(b, 99))

  proc pickSlot(x: var ReadableSlot): string = "read"
  proc pickSlot(x: var WritableSlot): string = "write"
  var b = Bad(v: 2)
  doAssert pickSlot(g) == "write"
  doAssert pickSlot(b) == "read"

block: # generic implementations and non-leakage across failed mode attempts
  type
    Box[T] = object
      val: T
    Holder = object
      n: int

  proc getSlot[T](b: var Box[T]): var T = b.val
  proc getVal[T](b: var Box[T]): T = b.val

  proc probe(h: var Holder; x: string) = discard
  proc probe(h: var Holder; x: var int) = inc x

  type
    MutGetter[T] = concept
      proc getSlot(x: var Self): var T
    MutValGetter[T] = concept
      proc getVal(x: var Self): var T
    MutProbe[T] = concept
      proc probe(x: var Self; y: var T)

  proc readMut[T](x: var MutGetter[T]): T =
    getSlot(x)

  proc runProbe[T](x: var MutProbe[T]; y: var T): string =
    probe(x, y)
    $T

  var bi = Box[int](val: 42)
  static:
    doAssert Box[int] is MutGetter[int]
    doAssert Box[int] isnot MutValGetter[int]
    doAssert Holder is MutProbe[int]
    doAssert Holder isnot MutProbe[string]
  doAssert readMut(bi) == 42

  var h = Holder()
  var k = 10
  doAssert runProbe(h, k) == "int"
  doAssert k == 11

block: # magic array/seq `[]` and `[]=` remain compatible
  type
    MutIndexable[T] = concept
      proc `[]`(x: Self; i: int): T
      proc `[]=`(x: var Self; i: int; v: T)

  static:
    doAssert array[3, int] is MutIndexable[int]
    doAssert seq[int] is MutIndexable[int]

block: # raises, noSideEffect, func, gcsafe, tags, forbids
  var globalCounter = 0
  var globalStr = "x"

  type
    TagA = object of RootEffect
    TagB = object of RootEffect

    ExplicitPure = object
    InferredPure = object
    RaisesValue = object
    RaisesKey = object
    RaisesIO = object
    SideEffectInt = object
    GcDirty = object
    OnlyDefect = object
    TaggedA = object
    TaggedB = object
    GenPure[T] = object
    GenDirty[T] = object
    Templated = object

  proc act(x: ExplicitPure): int {.raises: [], noSideEffect, gcsafe.} = 1
  proc act(x: InferredPure): int = 2
  proc act(x: RaisesValue): int =
    if false: raise newException(ValueError, "v")
    3
  proc act(x: RaisesKey): int =
    if false: raise newException(KeyError, "k")
    4
  proc act(x: RaisesIO): int =
    if false: raise newException(IOError, "io")
    5
  proc act(x: SideEffectInt): int {.raises: [].} =
    inc globalCounter
    globalCounter
  proc act(x: GcDirty): int {.raises: [].} =
    globalStr.add "y"
    globalStr.len
  proc act(x: OnlyDefect): int =
    if false: raise newException(Defect, "d")
    6
  proc act(x: TaggedA): int {.tags: [TagA].} = 7
  proc act(x: TaggedB): int {.tags: [TagB].} = 8
  func act[T](x: GenPure[T]): int {.raises: [].} = 9
  proc act[T](x: GenDirty[T]): int =
    inc globalCounter
    raise newException(ValueError, "g")
  template act(x: Templated): int = 10

  type
    AnyAct = concept
      proc act(x: Self): int
    NoRaise = concept
      proc act(x: Self): int {.raises: [].}
    RaisesValOnly = concept
      proc act(x: Self): int {.raises: [ValueError].}
    PureProc = concept
      proc act(x: Self): int {.noSideEffect.}
    PureFunc = concept
      func act(x: Self): int
    GcSafeAct = concept
      proc act(x: Self): int {.gcsafe.}
    OnlyTagA = concept
      proc act(x: Self): int {.tags: [TagA].}
    ForbidsTagB = concept
      proc act(x: Self): int {.forbids: [TagB].}

  static:
    # Unannotated accepts all including templates and throwing/impure procs
    doAssert ExplicitPure is AnyAct
    doAssert InferredPure is AnyAct
    doAssert RaisesIO is AnyAct
    doAssert SideEffectInt is AnyAct
    doAssert GcDirty is AnyAct
    doAssert GenPure[int] is AnyAct
    doAssert GenDirty[int] is AnyAct
    doAssert Templated is AnyAct

    # raises: []
    doAssert ExplicitPure is NoRaise
    doAssert InferredPure is NoRaise
    doAssert SideEffectInt is NoRaise
    doAssert OnlyDefect is NoRaise
    doAssert GenPure[int] is NoRaise
    doAssert RaisesValue isnot NoRaise
    doAssert RaisesKey isnot NoRaise
    doAssert RaisesIO isnot NoRaise
    doAssert GenDirty[int] isnot NoRaise
    doAssert Templated isnot NoRaise

    # raises: [ValueError] (subset + exception inheritance KeyError <: ValueError)
    doAssert ExplicitPure is RaisesValOnly
    doAssert InferredPure is RaisesValOnly
    doAssert RaisesValue is RaisesValOnly
    doAssert RaisesKey is RaisesValOnly
    doAssert RaisesIO isnot RaisesValOnly

    # noSideEffect and func
    doAssert ExplicitPure is PureProc
    doAssert InferredPure is PureProc
    doAssert GenPure[int] is PureProc
    doAssert SideEffectInt isnot PureProc
    doAssert GcDirty isnot PureProc
    doAssert GenDirty[int] isnot PureProc
    doAssert Templated isnot PureProc

    doAssert ExplicitPure is PureFunc
    doAssert InferredPure is PureFunc
    doAssert GenPure[int] is PureFunc
    doAssert SideEffectInt isnot PureFunc
    doAssert GcDirty isnot PureFunc
    doAssert GenDirty[int] isnot PureFunc
    doAssert Templated isnot PureFunc

    # gcsafe
    doAssert ExplicitPure is GcSafeAct
    doAssert InferredPure is GcSafeAct
    doAssert GcDirty isnot GcSafeAct

    # tags and forbids
    doAssert ExplicitPure is OnlyTagA
    doAssert TaggedA is OnlyTagA
    doAssert TaggedB isnot OnlyTagA
    doAssert TaggedA is ForbidsTagB
    doAssert TaggedB isnot ForbidsTagB

    # Concept-to-concept subset ordering for effects
    doAssert NoRaise is AnyAct
    doAssert AnyAct isnot NoRaise
    doAssert PureFunc is AnyAct
    doAssert AnyAct isnot PureFunc
    doAssert PureFunc is PureProc
    doAssert PureProc is PureFunc
    doAssert NoRaise is RaisesValOnly
    doAssert RaisesValOnly isnot NoRaise
    doAssert ForbidsTagB is AnyAct
    doAssert AnyAct isnot ForbidsTagB
    doAssert NoRaise isnot ForbidsTagB

  proc pick(x: AnyAct): string = "any"
  proc pick(x: NoRaise): string = "noraise"
  doAssert pick(ExplicitPure()) == "noraise"
  doAssert pick(RaisesIO()) == "any"
