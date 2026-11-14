## Independent baseline: may-initialized ownership is not definite initialization.
var released: array[9, int]

type Payload = object
  id: int
proc `=destroy`(value: var Payload) =
  if value.id != 0: inc released[value.id]
type Item = ref Payload

proc assignLocal(initialize: bool) =
  var value: Item
  if initialize: value = Item(id: 1)
  value = Item(id: 2)
  doAssert value.id == 2

proc assignResult(initialize: bool): Item =
  if initialize: result = Item(id: 3)
  result = Item(id: 4)

proc explicitReturn(initialize: bool): Item =
  if initialize: result = Item(id: 5)
  return Item(id: 6)

type Holder = object
  item: Item

proc assignPartiallyInitialized(initialize: bool) =
  var value: Holder
  if initialize: value.item = Item(id: 7)
  value = Holder(item: Item(id: 8))
  doAssert value.item.id == 8

proc exercise() =
  assignLocal(true)
  block:
    let value = assignResult(true)
    doAssert value.id == 4
  block:
    let value = explicitReturn(true)
    doAssert value.id == 6
  assignPartiallyInitialized(true)

exercise()
GC_fullCollect()
echo released
for id in 1 .. 8: doAssert released[id] == 1
