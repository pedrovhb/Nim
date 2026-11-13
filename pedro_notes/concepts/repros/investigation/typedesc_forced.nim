type
  Clean = object
  Dirty = object
var global: int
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
static:
  echo "callback raises []: ", Clean is NoRaise, " / ", Dirty is NoRaise
  echo "callback pure: ", Clean is Pure, " / ", Dirty is Pure

requireNoRaise[Clean](act)
requirePure[Clean](act)

proc requireConcept(x: NoRaise) = discard
requireConcept(Clean())
