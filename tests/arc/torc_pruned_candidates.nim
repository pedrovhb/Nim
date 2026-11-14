discard """
  output: "ORC pruned candidates remain collectible"
  joinable: false
  matrix: "--mm:orc; --mm:orc -d:nimOrcNoGen"
"""

type
  Node = ref NodeObj
  NodeObj = object
    next: Node
    payload: string
  ReleaseMode = enum
    noOwner, releaseBeforeFull, keepAcrossFull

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

proc ageChildren(root: Node) =
  # Queue both children before the initial collection, so neither starts an
  # age ahead and prevents its peer from reaching the pruning age.
  queueRoot(root.next)
  GC_fullCollect()
  for iteration in 1..3:
    queueRoot(root)
    doAssert GC_prepareOrc() > 0
    GC_runOrc()

proc checkCycle(mode: ReleaseMode) =
  GC_disableOrc()
  GC_fullCollect()
  let before = getOccupiedMem()
  var root = graph()
  ageChildren(root)
  var survivor: Node
  if mode != noOwner: survivor = root.next
  root = nil
  GC_runOrc()
  when not defined(nimOrcNoGen):
    doAssert GC_prepareOrc() > 0 # a pruned candidate must remain discoverable

  if mode == keepAcrossFull:
    GC_fullCollect()
  if survivor != nil:
    doAssert survivor.payload.len == 10_000
    doAssert survivor.next.payload.len == 20_000
    survivor.next = nil
    survivor = nil # exercises unregisterCycle on a retained candidate
  GC_fullCollect()
  doAssert GC_prepareOrc() == 0
  doAssert getOccupiedMem() <= before + 1024

var held: Node
var cleanupCalls = 0
type
  Cleanup = ref CleanupObj
  CleanupObj = object
    next: Cleanup
    releaseHeld: bool

proc newGarbageCycle() =
  let fresh = Node(payload: newString(5_000))
  fresh.next = fresh

proc `=destroy`(value: var CleanupObj) =
  if value.releaseHeld:
    inc cleanupCalls
    doAssert held != nil
    held.next = nil
    held = nil # unregister a retained root while the free loop is active
    newGarbageCycle() # register another root during that same free loop
  `=destroy`(value.next)

proc queueCleanup() =
  let cleanup = Cleanup(releaseHeld: true)
  cleanup.next = cleanup

proc checkDestructorMutation() =
  GC_disableOrc()
  GC_fullCollect()
  let before = getOccupiedMem()
  let beforeCalls = cleanupCalls
  var root = graph()
  ageChildren(root)
  held = root.next
  root = nil
  queueCleanup()
  GC_runOrc()
  doAssert held == nil
  doAssert cleanupCalls == beforeCalls + 1
  doAssert GC_prepareOrc() > 0 # destructor-created candidate was preserved
  GC_fullCollect()
  doAssert GC_prepareOrc() == 0
  doAssert getOccupiedMem() <= before + 1024

for repetition in 0..<4:
  for mode in ReleaseMode:
    checkCycle(mode)
  checkDestructorMutation()

echo "ORC pruned candidates remain collectible"
