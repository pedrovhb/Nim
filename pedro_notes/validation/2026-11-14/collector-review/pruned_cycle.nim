## A live parent ages two cyclic descendants, then drops its last external edge.
## GC_runOrc may prune an aged child before a later GC_fullCollect can find it.
type
  Node = ref NodeObj
  NodeObj = object
    next: Node
    payload: string

proc graph(): Node =
  let first = Node(payload: newString(10_000))
  let second = Node(payload: newString(20_000))
  first.next = second
  second.next = first
  result = Node(next: first)

proc alias(node: Node): Node {.noinline.} = node

proc queueRoot(node: Node) {.noinline.} =
  var temporary = alias(node)
  doAssert temporary.next != nil
  temporary = nil

const agingPasses {.intdefine.} = 3

when defined(inspectOrcHeader):
  proc header(node: Node): array[2, int] =
    # Probe-only view of the default ORC RefHeader on this native build.
    cast[ptr array[2, int]](cast[int](node) - 2 * sizeof(int))[]

GC_disableOrc()
GC_fullCollect()
let before = getOccupiedMem()
var root = graph()
when defined(equalizeAge):
  queueRoot(root.next)
GC_fullCollect()
for iteration in 1..agingPasses:
  queueRoot(root)
  doAssert GC_prepareOrc() > 0
  GC_runOrc()
  when defined(inspectOrcHeader):
    echo "pass=", iteration, " headers=", header(root), ";",
      header(root.next), ";", header(root.next.next)
root = nil
doAssert GC_prepareOrc() > 0
GC_runOrc()
let afterPartial = getOccupiedMem()
for iteration in 1..9:
  GC_fullCollect()
let afterFull = getOccupiedMem()
echo "generational=", not defined(nimOrcNoGen), " before=", before,
  " afterPartial=", afterPartial, " afterFull=", afterFull,
  " roots=", GC_prepareOrc()
doAssert afterFull <= before + 1024
