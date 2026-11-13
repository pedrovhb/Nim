discard """
  output: "Compiler metadata cycles and retained values passed"
  joinable: false
  matrix: "--mm:orc -d:nimCompilerCycleTracking"
"""

import ../../compiler/ast

proc makeCycles(count: int) =
  for index in 0..<count:
    let symbol = PSym(kindImpl: skType)
    let typ = PType(kind: tyObject)
    let node = PNode(kind: nkSym, sym: symbol, typField: typ)
    symbol.typImpl = typ
    symbol.astImpl = node
    typ.symImpl = symbol
    typ.nImpl = node

proc retainedValue(): PNode =
  let symbol = PSym(kindImpl: skType)
  let typ = PType(kind: tyInt)
  symbol.typImpl = typ
  typ.symImpl = symbol
  result = newIntNode(nkIntLit, 42)
  result.typField = typ
  result.comment = "retained metadata belongs to its live host value"

let retained = retainedValue()
GC_fullCollect()
let before = getOccupiedMem()
for repetition in 0..<4:
  makeCycles(10_000)
  GC_fullCollect()
  # Check native allocations, not a compiler-side object counter. The default
  # acyclic annotations retain megabytes for these symbol/node/type cycles.
  doAssert getOccupiedMem() <= before + 64 * 1024
  doAssert retained.intVal == 42
  doAssert retained.comment == "retained metadata belongs to its live host value"
  doAssert retained.typField.symImpl.typImpl == retained.typField

echo "Compiler metadata cycles and retained values passed"
