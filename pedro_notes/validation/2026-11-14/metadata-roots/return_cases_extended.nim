discard """
  matrix: "--mm:arc; --mm:orc"
  output: "return result overwrite ok"
"""

# An explicit return expression assigns to result. The old result may already
# own storage and must be released after the replacement has been evaluated.
var destroyed: array[32, int]

type
  Payload = object
    id: int
  Item = ref Payload

proc `=destroy`(p: var Payload) =
  if p.id != 0:
    inc destroyed[p.id]

proc firstWrite(): Item =
  return Item(id: 1)

proc returnNil(): Item =
  result = Item(id: 2)
  return nil

proc returnOwned(): Item =
  result = Item(id: 3)
  return Item(id: 4)

proc replacement(old: Item): Item =
  doAssert old.id == 5
  doAssert destroyed[5] == 0
  Item(id: 6)

proc useOldResult(): Item =
  result = Item(id: 5)
  return replacement(result)

proc selfReturn(): Item =
  result = Item(id: 7)
  return result

proc returnFromLoop(): Item =
  result = Item(id: 8)
  for i in 0 .. 1:
    if i == 1: return nil

proc failReplacement(old: Item): Item =
  doAssert old.id == 9
  doAssert destroyed[9] == 0
  raise newException(ValueError, "replacement failed")

proc catchReplacement(): Item =
  result = Item(id: 9)
  try:
    return failReplacement(result)
  except ValueError:
    # Evaluating the RHS must precede destruction of the previous result.
    doAssert destroyed[9] == 0
    doAssert result.id == 9
    return result

proc returnSequence(): seq[Item] =
  result = @[Item(id: 10)]
  return @[Item(id: 11)]

type Pair = tuple[item: Item, text: string]

proc returnAliasedField(): Pair =
  result = (Item(id: 12), "old")
  return (result.item, result.text & " replacement")

proc returnFinally(): Item =
  result = Item(id: 13)
  try:
    return Item(id: 14)
  finally:
    doAssert destroyed[13] == 1
    doAssert destroyed[14] == 0
    doAssert result.id == 14

proc conditionalFirstWrite(initialize: bool): Item =
  if initialize: result = Item(id: 15)
  return Item(id: 16)

proc initializeField(): Pair =
  result.item = Item(id: 17)
  return (Item(id: 18), "replacement")

type Link = ref object
  item: Item
  child: Link

proc returnChild(): Link =
  result = Link(item: Item(id: 19), child: Link(item: Item(id: 20)))
  return result.child

type Aggregate = object
  item: Item
  text: string

proc failText(old: Aggregate): string =
  doAssert old.item.id == 21
  doAssert destroyed[21] == 0
  raise newException(ValueError, "field evaluation failed")

proc returnConstructor(): Aggregate =
  result = Aggregate(item: Item(id: 21), text: "old")
  try:
    return Aggregate(item: Item(id: 22), text: failText(result))
  except ValueError:
    doAssert destroyed[21] == 0
    doAssert destroyed[22] == 1
    doAssert result.item.id == 21 and result.text == "old"
    return result

type MoveOnly = object
  id: int

proc `=destroy`(x: var MoveOnly) =
  if x.id != 0: inc destroyed[x.id]
proc `=copy`(dest: var MoveOnly, src: MoveOnly) {.error.}

proc returnMoveOnly(): MoveOnly =
  result = MoveOnly(id: 23)
  return result

proc exercise() =
  block:
    let value = firstWrite()
    doAssert value.id == 1
    doAssert destroyed[1] == 0
  doAssert destroyed[1] == 1
  doAssert returnNil() == nil
  doAssert destroyed[2] == 1
  block:
    let value = returnOwned()
    doAssert destroyed[3] == 1
    doAssert destroyed[4] == 0
    doAssert value.id == 4
  block:
    let value = useOldResult()
    doAssert destroyed[5] == 1
    doAssert destroyed[6] == 0
    doAssert value.id == 6
  block:
    let value = selfReturn()
    doAssert value.id == 7
    doAssert destroyed[7] == 0
  doAssert returnFromLoop() == nil
  doAssert destroyed[8] == 1
  block:
    let value = catchReplacement()
    doAssert value.id == 9
    doAssert destroyed[9] == 0
  block:
    let values = returnSequence()
    doAssert destroyed[10] == 1
    doAssert destroyed[11] == 0
    doAssert values.len == 1 and values[0].id == 11
  block:
    let value = returnAliasedField()
    doAssert value.item.id == 12
    doAssert value.text == "old replacement"
    doAssert destroyed[12] == 0
  block:
    let value = returnFinally()
    doAssert value.id == 14
  block:
    let value = conditionalFirstWrite(true)
    doAssert destroyed[15] == 1
    doAssert value.id == 16
  block:
    let value = conditionalFirstWrite(false)
    doAssert value.id == 16

  block:
    let value = initializeField()
    doAssert destroyed[17] == 1
    doAssert value.item.id == 18
  block:
    let value = returnChild()
    doAssert destroyed[19] == 1
    doAssert destroyed[20] == 0
    doAssert value.item.id == 20
  block:
    let value = returnConstructor()
    doAssert value.item.id == 21
  block:
    let value = returnMoveOnly()
    doAssert value.id == 23
    doAssert destroyed[23] == 0

exercise()
for id in 1 .. 23:
  if id == 16: continue
  doAssert destroyed[id] == 1
# The conditional first-write case returns an independent second value.
doAssert destroyed[16] == 2
echo "return result overwrite ok"
