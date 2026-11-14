## A partial collection must leave earlier candidates available to a full pass.
type Node = ref object
  next: Node
  payload: string

proc orphanCycle() =
  let first = Node(payload: newString(16 * 1024))
  let second = Node(payload: newString(16 * 1024))
  first.next = second
  second.next = first

GC_disableOrc()
GC_fullCollect()
let initial = getOccupiedMem()
orphanCycle()
let prefix = GC_prepareOrc()
doAssert prefix > 0
GC_partialCollect(prefix) # There are no newer candidates to collect.
let remaining = GC_prepareOrc()
GC_fullCollect()
let retained = getOccupiedMem() - initial
echo "prefixCandidates=", prefix, " afterPartial=", remaining,
     " retainedBytes=", retained
doAssert retained < 16 * 1024
