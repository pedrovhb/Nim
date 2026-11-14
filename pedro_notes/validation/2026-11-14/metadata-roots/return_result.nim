## Does an explicit return expression release the previous result value?
import std/json

var destroyed: int

type Payload = object
  value: int
proc `=destroy`(payload: var Payload) =
  inc destroyed

type RefPayload = ref Payload

proc replaceWithNil(): RefPayload {.noinline.} =
  result = RefPayload(value: 1)
  return nil

proc replaceInLoop(): RefPayload {.noinline.} =
  result = RefPayload(value: 2)
  for i in 0 .. 1:
    if i == 1: return nil

proc replaceByAssignment(): RefPayload {.noinline.} =
  result = RefPayload(value: 3)
  result = nil

proc explicitValue(): RefPayload {.noinline.} =
  result = RefPayload(value: 4)
  return RefPayload(value: 5)

proc clearStrings(): string {.noinline.} =
  result = newString(65536)
  result[0] = 'x'
  return ""

proc exercise(): array[4, int] =
  discard replaceWithNil()
  result[0] = destroyed
  discard replaceInLoop()
  result[1] = destroyed
  discard replaceByAssignment()
  result[2] = destroyed
  block:
    let value = explicitValue()
    doAssert value.value == 5
  result[3] = destroyed
  for i in 0 ..< 10: discard clearStrings()

let before = getOccupiedMem()
let counts = exercise()
GC_fullCollect()
echo %*{"nimVersion": NimVersion, "counts": counts,
  "afterGc": destroyed, "occupiedDelta": getOccupiedMem() - before}
doAssert destroyed == 5
