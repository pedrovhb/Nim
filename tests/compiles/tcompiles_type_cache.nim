discard """
  action: compile
"""

type
  Pair[T] = object
    a: T
    b: typeof((when T is int: {.error: "no int".} else: 1))

  RecNode[T] = object
    next: ref RecNode[T]
    meta: typeof((when T is int: {.error: "no int rec".} else: 1))

  NoCopy = object
    id: int

  Wrap[T] = object
    val: T

proc `=copy`(dst: var NoCopy; src: NoCopy) {.error: "NoCopy cannot be copied".}

static:
  # 1. Failed generic type instantiation inside compiles must not poison cache.
  doAssert not compiles((var x: Pair[int]; x))
  doAssert not compiles((var x: Pair[int]; x))
  doAssert compiles((var x: Pair[string]; x))

  # 2. Nested compiles: inner failure must not poison outer compiles or later checks.
  doAssert not compiles(block:
    discard compiles((var a: Pair[int]; a))
    var b: Pair[int]
    b
  )
  doAssert compiles(block:
    doAssert not compiles((var a: Pair[int]; a))
    var b: Pair[string]
    b
  )

  # 3. Recursive generic type whose body fails after early cacheTypeInst.
  doAssert not compiles((var n: RecNode[int]; n))
  doAssert not compiles((var n: RecNode[int]; n))
  doAssert compiles((var n: RecNode[string]; n))

  # 4. Post-index failure (e.g. destructor/copy check) inside compiles must also
  #    leave subsequent checks intact.
  doAssert not compiles(block:
    var a: Wrap[NoCopy]
    let b = a
    b
  )
  doAssert compiles(block:
    var a: Wrap[NoCopy]
    a.val.id
  )

var okPair: Pair[string]
okPair.a = "hi"
var okNode: RecNode[string]
doAssert okPair.a == "hi" and okNode.meta == 1
