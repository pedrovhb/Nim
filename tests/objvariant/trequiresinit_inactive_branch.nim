discard """
  matrix: "--mm:arc; --mm:orc"
  targets: "c js"
  output: ""
"""

type
  Lin {.requiresInit.} = object
    id: int
    tag: string = "default-tag"

  LinCase {.requiresInit.} = object
    case active: bool
    of true:
      payload: string
    of false:
      code: int

  Res[T, E] = object
    case ok: bool
    of true:
      val: T
    of false:
      err: E

  ResReq[T, E] {.requiresInit.} = object
    meta: int
    case ok: bool
    of true:
      val: T
    of false:
      err: E

  Opt[T] = object
    case has: bool
    of true:
      val: T
    of false:
      discard

  OuterNested = object
    case a: bool
    of true:
      case b: bool
      of true:
        x: Lin
      of false:
        y: LinCase
    of false:
      z: int

proc `=copy`(dst: var Lin, src: Lin) {.error: "Lin no copy".}
proc `=destroy`(x: Lin) {.error: "Lin leak".}

proc `=copy`(dst: var LinCase, src: LinCase) {.error: "LinCase no copy".}
proc `=destroy`(x: LinCase) {.error: "LinCase leak".}

proc consumeLin(x: sink Lin): int =
  var local = ensureMove(x)
  result = local.id + local.tag.len
  reset(local.tag)
  wasMoved(local)

proc consumeLinCase(x: sink LinCase): int =
  var local = ensureMove(x)
  if local.active:
    result = local.payload.len
    reset(local.payload)
  else:
    result = local.code
  wasMoved(local)

proc makeErr[T](msg: string): Res[T, string] =
  Res[T, string](ok: false, err: msg)

proc makeOk[T](v: sink T): Res[T, string] =
  Res[T, string](ok: true, val: ensureMove(v))

proc makeNone[T](): Opt[T] =
  Opt[T](has: false)

proc makeSome[T](v: sink T): Opt[T] =
  Opt[T](has: true, val: ensureMove(v))

proc runAll(): int =
  var r1 = makeErr[Lin]("failed")
  if r1.ok:
    result += consumeLin(move(r1.val))
  else:
    result += r1.err.len
    reset(r1.err)
  wasMoved(r1)

  var r2 = makeOk(Lin(id: 7))
  if r2.ok:
    result += consumeLin(move(r2.val))
  else:
    reset(r2.err)
  wasMoved(r2)

  var r3 = makeErr[LinCase]("nope")
  if r3.ok:
    result += consumeLinCase(move(r3.val))
  else:
    result += r3.err.len
    reset(r3.err)
  wasMoved(r3)

  var r4 = makeOk(LinCase(active: true, payload: "ok"))
  if r4.ok:
    result += consumeLinCase(move(r4.val))
  else:
    reset(r4.err)
  wasMoved(r4)

  var o1 = makeNone[Lin]()
  if o1.has:
    result += consumeLin(move(o1.val))
  wasMoved(o1)

  var o2 = makeNone[LinCase]()
  if o2.has:
    result += consumeLinCase(move(o2.val))
  wasMoved(o2)

  var o3 = makeSome(Lin(id: 3))
  if o3.has:
    result += consumeLin(move(o3.val))
  wasMoved(o3)

  var rr = ResReq[LinCase, string](meta: 9, ok: false, err: "bad")
  result += rr.meta + rr.err.len
  reset(rr.err)
  wasMoved(rr)

  var on1 = OuterNested(a: false, z: 42)
  result += on1.z
  wasMoved(on1)

  var on2 = OuterNested(a: true, b: true, x: Lin(id: 5))
  result += consumeLin(move(on2.x))
  wasMoved(on2)

const vmRes = runAll()
let rtRes = runAll()
doAssert rtRes == vmRes
