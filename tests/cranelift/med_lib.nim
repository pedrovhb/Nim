import std/[tables, json, strutils, sequtils, algorithm, math]

type
  Item* = ref object
    name*: string
    score*: float64
    tags*: seq[string]

proc scoreItems*(items: seq[Item], bias: float64): Table[string, float64] =
  result = initTable[string, float64]()
  for it in items:
    var s = it.score + bias
    for t in it.tags:
      s += float64(t.len) * 0.5
    result[it.name] = s

proc toSummaryJson*(tbl: Table[string, float64]): string =
  var keys = toSeq(tbl.keys)
  keys.sort()
  var obj = newJObject()
  for k in keys:
    obj[k] = %tbl[k]
  result = $obj
