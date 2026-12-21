discard """
  action: "run"
"""

from mcleancore_base_obj import BaseObj, BaseRef, NamedObj, NamedHolder,
  NamedRef, NamedPtr, GenBase, GenNamedObj, GenNamedRef, borrowNamed
from mcleancore_sub_obj import SubObj, GrandSubObj, SubRef, SubNamedObj,
  SubNamedRef, GenSub, OrphanRef

# 1-overload base anchors (none of the real ops are imported!)
proc describe(x: int): string = "int:" & $x
proc onlyBase(x: int): string = "int-onlyBase"
proc onlyBaseRef(x: int): string = "int-onlyBaseRef"
proc readNamed(x: int): int = x
proc readNamedRef(x: int): int = x
proc readNamedPtr(x: int): int = x
proc readGenNamedRef(x: int): int = x
proc readGenBase(x: int): int = x
proc onlySubNamed(x: int): string = "int"
proc orphanOp(x: int): int = x

# Concept checks with lent return, ref FooObj, and object inheritance (zero ops needed!)
type
  HasOnlyBase = concept
    proc onlyBase(x: Self): string
  HasBorrowSelf = concept
    proc borrowSelf(x: Self): lent Self
  HasReadNamedRef = concept
    proc readNamedRef(x: Self): int

static:
  doAssert BaseObj is HasOnlyBase
  doAssert SubObj is HasOnlyBase
  doAssert GrandSubObj is HasOnlyBase
  doAssert NamedObj is HasBorrowSelf
  doAssert NamedRef is HasReadNamedRef

# Also verify via generic procs (testing Component 2 + Component 4 together)
proc callDescribe[T](x: T): string = describe(x)
proc callDescribeUfcs[T](x: T): string = x.describe()
proc callOnlyBase[T](x: T): string = onlyBase(x)
proc callOnlyBaseRef[T](x: T): string = onlyBaseRef(x)
proc callReadNamed[T](x: T): int = readNamed(x)
proc callReadNamedUfcs[T](x: T): int = x.readNamed()
proc callReadNamedRef[T](x: T): int = readNamedRef(x)
proc callReadGenNamedRef[T](x: T): auto = readGenNamedRef(x)
proc callReadGenBase[T](x: T): auto = readGenBase(x)

proc runNominalChecks(): seq[string] =
  let b = BaseObj(id: 1)
  let s = SubObj(id: 2, extra: 20)
  let g = GrandSubObj(id: 3, extra: 30, leaf: 300)
  let br = BaseRef(id: 4)
  let sr = SubRef(id: 5, extra: 50)
  let nr = NamedRef(val: 11)
  let holder = NamedHolder(inner: NamedObj(val: 13))
  let snr = SubNamedRef(id: 6, tag: "ok")
  let gnr = GenNamedRef[string](item: "gen-ref")
  let gs = GenSub[string](item: "gen-sub", extra: 7)

  result.add callDescribe(b)
  result.add callDescribe(s)
  result.add callDescribeUfcs(s)
  result.add callDescribe(g)
  result.add callOnlyBase(s)
  result.add callOnlyBase(g)
  result.add callDescribe(br)
  result.add callDescribe(sr)
  result.add callOnlyBaseRef(sr)
  # Direct + generic + UFCS calls receiving a `lent NamedObj` expression (`tyLent`)
  result.add $readNamed(borrowNamed(holder))
  result.add $borrowNamed(holder).readNamed()
  result.add $callReadNamed(borrowNamed(holder))
  result.add $callReadNamedUfcs(borrowNamed(holder))
  result.add $callReadNamedRef(nr)
  result.add onlySubNamed(snr)
  result.add callReadGenNamedRef(gnr)
  result.add callReadGenBase(gs)

const expected = @[
  "BaseObj:1",
  "SubObj:2:20",
  "SubObj:2:20",
  "SubObj:3:30",
  "onlyBase:2",
  "onlyBase:3",
  "BaseRef:4",
  "SubRef:5:50",
  "onlyBaseRef:5",
  "13",
  "13",
  "13",
  "13",
  "22",
  "SubNamed:ok",
  "gen-ref",
  "gen-sub",
]

const vmRes = runNominalChecks()
doAssert vmRes == expected
doAssert runNominalChecks() == expected

# Runtime ptr test (addr not supported for const VM ptr)
var noVar = NamedObj(val: 17)
let np: NamedPtr = addr noVar
doAssert readNamedPtr(np) == 51
doAssert np.readNamedPtr() == 51

# Orphan rule MUST stay intact: `OrphanRef = ref NamedObj` in `mcleancore_sub_obj`
# must NOT attach `mcleancore_sub_obj.orphanOp`, though it DOES inherit ops from `NamedObj`'s own module!
let orph = OrphanRef(val: 19)
doAssert readNamedRef(orph) == 38
static:
  doAssert not compiles(block:
    let o = OrphanRef(val: 19)
    discard orphanOp(o)
  )
  doAssert not compiles(block:
    let o = OrphanRef(val: 19)
    discard o.orphanOp()
  )
