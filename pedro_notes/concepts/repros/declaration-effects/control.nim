type
  Clean = object
  Dirty = object
var global: int
proc act(x: Clean): int {.raises: [], noSideEffect, gcsafe.} = 1
proc act(x: Dirty): int =
  inc global
  raise newException(ValueError, "bad")
type
  NoRaise = concept x
    block:
      let operation: proc(x: type(x)): int {.nimcall, raises: [].} = act
  Pure = concept x
    block:
      let operation: proc(x: type(x)): int {.nimcall, noSideEffect.} = act
static:
  echo "proc type raises []: ", Clean is NoRaise, " / ", Dirty is NoRaise
  echo "proc type pure: ", Clean is Pure, " / ", Dirty is Pure
