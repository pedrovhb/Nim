## Minimal symbol/type reference cycle, independent of the VM or global decoder.
import compiler/astdef
import std/json

proc makeCycles(count: int) =
  for index in 0..<count:
    let symbol = PSym(kindImpl: skType)
    let typ = PType(kind: tyObject)
    symbol.typImpl = typ
    typ.symImpl = symbol

GC_fullCollect()
let before = getOccupiedMem()
makeCycles(10_000)
GC_fullCollect()
echo %*{"experiment": "symbol-type-cycles", "before": before,
  "after": getOccupiedMem(), "pairCount": 10_000,
  "cycleProbe": defined(vmCycleProbe)}
