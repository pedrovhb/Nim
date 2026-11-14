discard """
  output: "Partial ORC candidate preservation passed"
  joinable: false
  matrix: "--mm:orc; --mm:orc -d:nimOrcNoGen"
"""

type
  Node = ref NodeObj
  NodeObj = object
    id: int
    next: Node
    payload: string

var destroyed: array[20, int]

proc `=destroy`(node: var NodeObj) =
  if node.id != 0: inc destroyed[node.id]
  `=destroy`(node.next)
  `=destroy`(node.payload)

proc orphanCycle(firstId, secondId: int) =
  let first = Node(id: firstId, payload: newString(4096))
  let second = Node(id: secondId, payload: newString(4096))
  first.next = second
  second.next = first

proc enqueue(node: Node) =
  var owners = @[node]
  owners.setLen(0)

proc checkDestroyed(ids: openArray[int]) =
  for id in ids: doAssert destroyed[id] == 1

GC_disableOrc()
GC_fullCollect()

block separateGraphs:
  orphanCycle(1, 2)
  let boundary = GC_prepareOrc()
  doAssert boundary > 0
  orphanCycle(3, 4)
  GC_partialCollect(boundary)
  checkDestroyed([3, 4])
  doAssert destroyed[1] == 0 and destroyed[2] == 0
  GC_fullCollect()
  checkDestroyed([1, 2])

block emptySuffix:
  orphanCycle(5, 6)
  let boundary = GC_prepareOrc()
  GC_partialCollect(boundary)
  doAssert destroyed[5] == 0 and destroyed[6] == 0
  GC_fullCollect()
  checkDestroyed([5, 6])
  # The saved boundary may exceed the now-empty queue after collection.
  GC_partialCollect(boundary)

block graphCrossesBoundary:
  var older = Node(id: 7, payload: newString(4096))
  older.next = older
  enqueue(older)
  let boundary = GC_prepareOrc()
  var newer = Node(id: 8, payload: newString(4096))
  newer.next = older
  older.next = newer
  older = nil
  newer = nil
  GC_partialCollect(boundary)
  # A prefix node reached by the selected graph may be collected with it.
  checkDestroyed([7, 8])
  GC_fullCollect()
  checkDestroyed([7, 8])

block livePrefix:
  var live = Node(id: 9, payload: "still live")
  live.next = live
  enqueue(live)
  let boundary = GC_prepareOrc()
  orphanCycle(10, 11)
  GC_partialCollect(boundary)
  checkDestroyed([10, 11])
  doAssert live.payload == "still live" and destroyed[9] == 0
  GC_fullCollect()
  doAssert live.next == live and destroyed[9] == 0
  live = nil
  GC_fullCollect()
  checkDestroyed([9])

block wholeQueue:
  orphanCycle(12, 13)
  GC_partialCollect(0)
  checkDestroyed([12, 13])

block scannedPrefixCompaction:
  var older = Node(id: 14, payload: newString(4096))
  older.next = older
  enqueue(older)
  var firstLive = Node(id: 15, payload: "first retained")
  var secondLive = Node(id: 16, payload: "second retained")
  enqueue(firstLive)
  enqueue(secondLive)
  let boundary = GC_prepareOrc()
  doAssert boundary >= 3
  var newer = Node(id: 17, payload: newString(4096))
  newer.next = older
  older.next = newer
  older = nil
  newer = nil
  # This live suffix candidate prevents the all-garbage shortcut. The cycle
  # crossing the boundary must also be collected by the normal scanning path.
  var suffixLive = Node(id: 18, payload: "live suffix")
  enqueue(suffixLive)
  GC_partialCollect(boundary)
  checkDestroyed([14, 17])
  doAssert destroyed[15] == 0 and destroyed[16] == 0 and destroyed[18] == 0
  doAssert firstLive.payload == "first retained"
  doAssert secondLive.payload == "second retained"
  doAssert suffixLive.payload == "live suffix"
  # Collecting the older prefix node moved both retained candidates. Releasing
  # the first must unregister its new slot and update the second candidate.
  firstLive = nil
  checkDestroyed([15])
  GC_fullCollect()
  doAssert destroyed[16] == 0 and destroyed[18] == 0
  doAssert secondLive.payload == "second retained"
  doAssert suffixLive.payload == "live suffix"
  secondLive = nil
  suffixLive = nil
  checkDestroyed([14, 15, 16, 17, 18])
  GC_fullCollect()
  checkDestroyed([14, 15, 16, 17, 18])

GC_fullCollect() # Also release the now-empty candidate buffer.
echo "Partial ORC candidate preservation passed"
