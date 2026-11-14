var created, destroyed: int

type Payload = object
  id: int

proc `=destroy`(value: var Payload) =
  if value.id != 0: inc destroyed

type Item = ref Payload

proc makeItem(): Item =
  inc created
  result = Item(id: created)

proc replaceThroughAlias() =
  var value: Item
  let alias = addr value
  alias[] = makeItem()
  value = makeItem()
  doAssert value.id == 2

replaceThroughAlias()
echo "created=", created, " destroyed=", destroyed
doAssert created == destroyed
