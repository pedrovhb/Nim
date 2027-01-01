discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c --mm:arc; c --mm:orc; js; check"
"""

type
  LinA = object
    id: int
  LinB = object
    id: int

proc `=copy`(dst: var LinA, src: LinA) {.error: "LinA no copy".}
proc `=destroy`(x: LinA) {.error: "LinA leak".}

proc `=copy`(dst: var LinB, src: LinB) {.error: "LinB no copy".}
proc `=destroy`(x: LinB) {.error: "LinB leak".}

proc makePair(): (LinA, LinB) = (LinA(id: 1), LinB(id: 2))
proc makeNested(): (int, (LinA, int)) = (1, (LinA(id: 2), 3))
proc dropA(x: sink LinA) = (var l = ensureMove(x); wasMoved(l))
proc dropPair(x: sink (LinA, LinB)) =
  let (a, b) = x
  dropA(a)
  var lb = ensureMove(b)
  wasMoved(lb)

proc discardSecond() =
  let (a, _) = makePair() #[tt.Error
          ^ '=destroy' is not available for type <LinB>; routine: discardSecond; LinB leak]#
  dropA(a)

proc discardFirst() =
  let (_, b) = makePair() #[tt.Error
       ^ '=destroy' is not available for type <LinA>; routine: discardFirst; LinA leak]#
  var lb = ensureMove(b)
  wasMoved(lb)

proc discardNested() =
  let (n, (_, m)) = makeNested() #[tt.Error
           ^ '=destroy' is not available for type <LinA>; routine: discardNested; LinA leak]#
  discard n + m

proc forgetSecond() =
  let (a, b) = makePair() #[tt.Error
          ^ '=destroy' is not available for type <LinB>; routine: forgetSecond; LinB leak]#
  dropA(a)

proc reuseAfterUnpack() =
  var p = makePair()
  let (a, b) = p #[tt.Error
               ^ '=copy' is not available for type <(LinA, LinB)>; requires a copy because it's not the last read of 'p'; another read is done here: tlinear_tuple_unpack_leaks.nim(55, 12); routine: reuseAfterUnpack]#
  dropA(a)
  var lb = ensureMove(b)
  wasMoved(lb)
  dropPair(p)

discardSecond()
discardFirst()
discardNested()
forgetSecond()
reuseAfterUnpack()
