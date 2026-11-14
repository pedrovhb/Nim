import std/json
var destroyed: array[4, int]
type Payload = object
  id: int
proc `=destroy`(p: var Payload) =
  if p.id != 0: inc destroyed[p.id]
type Item = ref Payload
type Aggregate = object
  item: Item
  text: string
proc fail(old: Aggregate): string =
  doAssert old.item.id == 1
  doAssert destroyed[1] == 0
  raise newException(ValueError, "late constructor field")
proc exercise() =
  var value = Aggregate(item: Item(id: 1), text: "old")
  try:
    value = Aggregate(item: Item(id: 2), text: fail(value))
  except ValueError:
    doAssert value.item.id == 1 and value.text == "old"
    doAssert destroyed[1] == 0
exercise()
GC_fullCollect()
echo %*{"destroyedOld": destroyed[1], "destroyedStaged": destroyed[2]}
doAssert destroyed[1] == 1 and destroyed[2] == 1
