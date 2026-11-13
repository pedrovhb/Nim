type
  Clean = object
  Dirty = object
var global: int
proc act(x: Clean): int {.raises: [], noSideEffect, gcsafe.} = 1
proc act(x: Dirty): int =
  inc global
  raise newException(ValueError, "bad")
type
  NoRaise = concept
    proc act(x: Self): int {.raises: [].}
  Pure = concept
    proc act(x: Self): int {.noSideEffect.}
  FuncLike = concept
    func act(x: Self): int
static:
  echo "raises []: ", Clean is NoRaise, " / ", Dirty is NoRaise
  echo "noSideEffect: ", Clean is Pure, " / ", Dirty is Pure
  echo "func: ", Clean is FuncLike, " / ", Dirty is FuncLike
