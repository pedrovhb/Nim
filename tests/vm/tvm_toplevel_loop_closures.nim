discard """
  targets: "c"
  matrix: "--mm:arc; --mm:orc"
"""

import std/tables

# Regression test for two VM top-level loop + closure bugs:
# 1. `vmgen.isGlobal` excluded `skForVar`, causing closures referencing a
#    module-level `for` variable to read an uninitialized local slot in
#    nimscript/REPL or fail `cannot evaluate at compile time` in `static:`.
# 2. `injectdestructors.pVarTopLevel` hoists `=destroy(v)` ahead of `var v`
#    for module-level loop variables captured by closures (`outlivesScope`);
#    `vmgen.globalAddress` lazily ran `s.astdef` via shallow `CopyMem` right
#    before `=destroy(v)` freed it (UAF/double-free in nimscript/REPL, and
#    `cannot evaluate at compile time` in `static:`).

static:
  # Top-level `for` variable (seq items) referenced by closure
  var seqOut: seq[string] = @[]
  for k in @["alpha", "beta"]:
    let f = proc(x: string): bool = x == k
    doAssert f(k)
    doAssert not f("other")
    seqOut.add(k)
  doAssert seqOut == @["alpha", "beta"]

  # Top-level `for` variable (OrderedTable.pairs lent key/value) + closure
  var tbl = initOrderedTable[string, seq[int]]()
  tbl["a.py"] = @[1, 2]
  tbl["b.py"] = @[3]
  var tblCounts: seq[(string, int)] = @[]
  for path, xs in tbl.pairs:
    let pred = proc(p: string): bool = p == path
    doAssert pred(path)
    doAssert not pred("none.py")
    tblCounts.add((path, xs.len))
  doAssert tblCounts == @[("a.py", 2), ("b.py", 1)]

  # Top-level `while` loop with managed local captured by closure (pVarTopLevel)
  let items = @["first.nim", "second.nim", "third.nim"]
  var wi = 0
  var whileOut: seq[string] = @[]
  while wi < items.len:
    let cur = items[wi]
    let f = proc(): string = cur
    doAssert cur == items[wi]
    doAssert f() == items[wi]
    whileOut.add(f())
    inc wi
  doAssert whileOut == items

  # Mutable `mitems` / `mpairs` top-level `for` captured by closure
  var mutSeq = @["x", "y"]
  for elem in mitems(mutSeq):
    let bump = proc() = elem.add("!")
    bump()
  doAssert mutSeq == @["x!", "y!"]

  for k, v in mpairs(tbl):
    let appendLen = proc() = v.add(k.len)
    appendLen()
  doAssert tbl["a.py"] == @[1, 2, 4]
  doAssert tbl["b.py"] == @[3, 4]

  # Nested top-level `for` loops captured by closure
  var pairsOut: seq[string] = @[]
  for a in @["p", "q"]:
    for b in @["1", "2"]:
      let f = proc(): string = a & ":" & b
      pairsOut.add(f())
  doAssert pairsOut == @["p:1", "p:2", "q:1", "q:2"]

  # Custom `=destroy` inside top-level loop captured by closure
  var destroyed: seq[string] = @[]
  type Tracked = object
    val: string
  proc `=destroy`(x: Tracked) =
    if x.val.len > 0:
      destroyed.add(x.val)
  var readVals: seq[string] = @[]
  var ti = 0
  while ti < 3:
    let t = Tracked(val: "v" & $ti)
    let f = proc(): string = t.val
    readVals.add(f())
    inc ti
  doAssert readVals == @["v0", "v1", "v2"]
  doAssert destroyed == @["v0", "v1"]

const constFromLoop = block:
  var acc: seq[string] = @[]
  for k in @["one", "two"]:
    let copyK = k & "!"
    let f = proc(x: string): bool = x == k and copyK == k & "!"
    if f(k):
      acc.add(copyK)
  acc

doAssert constFromLoop == @["one!", "two!"]
