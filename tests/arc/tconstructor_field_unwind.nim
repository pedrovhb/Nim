discard """
  matrix: "--mm:arc --exceptions:goto; --mm:arc --exceptions:setjmp; --mm:orc --exceptions:goto; --mm:orc --exceptions:setjmp"
  output: "constructor field unwind ok"
"""

var destroyed: array[32, int]
type Payload = object
  id: int
proc `=destroy`(p: var Payload) =
  if p.id != 0: inc destroyed[p.id]

type
  Item = ref Payload
  Aggregate = object
    first: Item
    second: Item
    text: string

proc fail(old: Aggregate): string =
  doAssert old.first.id == 1
  doAssert old.text == "old"
  doAssert destroyed[1] == 0
  raise newException(ValueError, "late field failed")

proc failFirst(): Item =
  raise newException(ValueError, "first field failed")

proc retryText(old: Aggregate; iteration: int): string =
  doAssert old.first.id == 9 and destroyed[9] == 0
  if iteration < 2: raise newException(ValueError, "retry field failed")
  old.text & " succeeded"

proc exercise() =
  block:
    var value = Aggregate(first: Item(id: 1), text: "old")
    try:
      value = Aggregate(first: Item(id: 2), second: Item(id: 3), text: fail(value))
    except ValueError:
      doAssert destroyed[1] == 0
      doAssert destroyed[2] == 1 and destroyed[3] == 1
      doAssert value.first.id == 1 and value.text == "old"
    try:
      value = Aggregate(first: failFirst(), second: Item(id: 4), text: "unreached")
    except ValueError:
      doAssert destroyed[1] == 0
      doAssert destroyed[4] == 0
      doAssert value.first.id == 1
  block:
    var value = Aggregate(first: Item(id: 5), text: "prefix")
    value = Aggregate(first: Item(id: 6), second: Item(id: 7), text: value.text & " suffix")
    doAssert destroyed[5] == 1
    doAssert destroyed[6] == 0 and destroyed[7] == 0
    doAssert value.first.id == 6 and value.second.id == 7
    doAssert value.text == "prefix suffix"
  block:
    var value = Aggregate(first: Item(id: 8), text: "aliased")
    value = Aggregate(first: value.first, text: value.text & " field")
    doAssert destroyed[8] == 0
    doAssert value.first.id == 8 and value.text == "aliased field"

  block:
    var value = Aggregate(first: Item(id: 9), text: "retry")
    for iteration in 0 .. 2:
      try:
        value = Aggregate(first: Item(id: 10 + iteration),
          second: Item(id: 13 + iteration), text: retryText(value, iteration))
      except ValueError:
        doAssert destroyed[9] == 0
        doAssert destroyed[10 + iteration] == 1
        doAssert destroyed[13 + iteration] == 1
        doAssert value.first.id == 9 and value.text == "retry"
    doAssert value.first.id == 12 and value.second.id == 15
    doAssert value.text == "retry succeeded"
    doAssert destroyed[9] == 1
    doAssert destroyed[12] == 0 and destroyed[15] == 0

exercise()
for id in [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]:
  doAssert destroyed[id] == 1
# The field after the throwing first field was never evaluated.
doAssert destroyed[4] == 0
echo "constructor field unwind ok"
