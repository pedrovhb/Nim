discard """
  matrix: "--mm:arc --exceptions:goto; --mm:orc --exceptions:goto; --mm:arc --exceptions:setjmp -d:release; --mm:orc --exceptions:setjmp -d:release; --backend:cpp --mm:orc"
  output: "ok"
"""

# The first write may use a fast assignment. Its RHS still needs owners
# for the elements that have completed when a later element raises.
type
  Payload = object
    id: int
  Item = ref Payload
  Pair = object
    x, y: Item

var destroyed: array[10, int]

proc `=destroy`(p: var Payload) =
  if p.id != 0: inc destroyed[p.id]

proc make(id: int): Item =
  if id == 0: raise newException(ValueError, "stop")
  Item(id: id)

proc test() =
  var p: Pair
  try:
    p = Pair(x: Item(id: 1), y: make(0))
  except ValueError:
    doAssert p.x == nil and destroyed[1] == 1
  var a: array[2, Item]
  try:
    a = [Item(id: 2), make(0)]
  except ValueError:
    doAssert a[0] == nil and destroyed[2] == 1
  var t: (Item, Item)
  try:
    t = (Item(id: 3), make(0))
  except ValueError:
    doAssert t[0] == nil and destroyed[3] == 1
  var s: seq[Item]
  try:
    s = @[Item(id: 4), make(0)]
  except ValueError:
    doAssert s.len == 0 and destroyed[4] == 1

  var existing = [Item(id: 5), Item(id: 6)]
  try:
    existing = [Item(id: 7), make(0)]
  except ValueError:
    doAssert existing[0].id == 5 and existing[1].id == 6
    doAssert destroyed[7] == 1
  existing = [Item(id: 8), make(9)]
  doAssert existing[0].id == 8 and existing[1].id == 9
  doAssert destroyed[8] == 0 and destroyed[9] == 0

test()
for id in 1..9: doAssert destroyed[id] == 1, $destroyed
echo "ok"
