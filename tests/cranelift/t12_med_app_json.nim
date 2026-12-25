import std/[strutils, json, tables]
import med_lib

proc runApp*(): string =
  var items: seq[Item] = @[]
  for i in 0 ..< 50:
    items.add Item(name: "item_" & $i, score: float64(i) * 1.25, tags: @["alpha", "beta_" & $i])
  let tbl = scoreItems(items, 3.0)
  result = toSummaryJson(tbl)

when isMainModule:
  echo runApp().len
