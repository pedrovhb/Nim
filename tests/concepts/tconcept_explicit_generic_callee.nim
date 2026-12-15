discard """
  action: "run"
"""

# Regression tests for explicit generic callees (`helper[T](...)`) and
# indexed callables (`x[0](...)`) inside expression-style concepts.

block: # callback effect checks via explicit generic helper[T] and helper[typeof(x)]
  type
    Clean = object
    Dirty = object

  var global = 0
  proc act(x: Clean): int {.raises: [], noSideEffect, gcsafe.} = 1
  proc act(x: Dirty): int =
    inc global
    raise newException(ValueError, "bad")

  proc requireNoRaise[T](operation: proc(x: T): int {.nimcall, raises: [].}) = discard
  proc requirePure[T](operation: proc(x: T): int {.nimcall, noSideEffect.}) = discard

  type
    NoRaise = concept type T
      requireNoRaise[T](act)
    Pure = concept type T
      requirePure[T](act)
    ValueTypeNoRaise = concept x
      requireNoRaise[typeof(x)](act)

  static:
    doAssert Clean is NoRaise
    doAssert Dirty isnot NoRaise
    doAssert Clean is Pure
    doAssert Dirty isnot Pure
    doAssert Clean is ValueTypeNoRaise
    doAssert Dirty isnot ValueTypeNoRaise

block: # multi-arg & static generic parameters in explicit concept callees
  type
    Good = object
    Bad = object

  proc tag(x: Good): int = 42
  proc tag(x: Bad): string = "no"

  proc checkSig[T, R; N: static int](f: proc(x: T): R {.nimcall.}) =
    static: doAssert N == 4

  type
    IntTagged = concept type T
      checkSig[T, int, 4](tag)

  static:
    doAssert Good is IntTagged
    doAssert Bad isnot IntTagged

block: # late-bound (post-concept) generic callee stays deferred until matching
  type
    LateCheck = concept type T
      lateHelper[T](default(T))

    Alpha = object
      v: int
    Beta = object

  proc lateHelper[T](x: T) =
    discard x.v

  static:
    doAssert Alpha is LateCheck
    doAssert Beta isnot LateCheck

block: # indexed concept variable call `x[0](1)` still binds `x`
  type
    FnHolder = object
      fns: array[1, proc(a: int): int {.nimcall.}]
    NoFn = object
      vals: array[1, int]

  proc `[]`(h: FnHolder; i: int): proc(a: int): int {.nimcall.} = h.fns[i]
  proc `[]`(h: NoFn; i: int): int = h.vals[i]

  type
    HasCallableSlot = concept x
      x[0](1) is int

  static:
    doAssert FnHolder is HasCallableSlot
    doAssert NoFn isnot HasCallableSlot
