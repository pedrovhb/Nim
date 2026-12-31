discard """
  targets: "c cpp"
"""

# Verify concrete, qualified, dependent, and generic-alias generic types inside
# generic declaration concepts (new-style `concept`).

type
  Wrapper[T] = object
    val: T

  OtherWrapper[T] = object
    val: T

  WrapperAlias[T] = Wrapper[T]
  TwoHopSlice[T] = Slice[T]
  WrappedSlice[T] = Slice[Wrapper[T]]

  CursorConcrete[S] = concept
    func value(p: Self): S
    func bounds(p: Self): HSlice[float64, float64]

  CursorQual[S] = concept
    func value(p: Self): S
    func bounds(p: Self): system.HSlice[float64, float64]

  CursorSlice[S] = concept
    func value(p: Self): S
    func bounds(p: Self): Slice[float64]

  CursorWrapper[S] = concept
    func value(p: Self): S
    func wrapped(p: Self): Wrapper[float64]

  CursorWrapperAlias[S] = concept
    func value(p: Self): S
    func wrapped(p: Self): WrapperAlias[float64]

  CursorDepHSlice[S] = concept
    func value(p: Self): S
    func bounds(p: Self): HSlice[S, S]

  CursorDepSlice[S] = concept
    func bounds(p: Self): Slice[S]

  CursorTwoHop[S] = concept
    func bounds(p: Self): TwoHopSlice[S]

  CursorNested[S] = concept
    func wrappedBounds(p: Self): WrappedSlice[S]

  CursorDualSlice[S] = concept
    func fbounds(p: Self): Slice[S]
    func ibounds(p: Self): Slice[int]

  CursorReverse[S] = concept
    func sliceBounds(p: Self): HSlice[S, S]

  SubCursor[S] = concept of CursorConcrete[S]
    func tag(p: Self): string

  SubCursorF64 = concept of CursorConcrete[float64]
    func tag(p: Self): string

  GoodF64 = object
    v, lo, hi: float64

  GoodF32 = object
    v, lo, hi: float32

  BadBounds = object
    v: float64

  MixedBounds = object
  WrongWrapper = object
  MissingTag = object
    v: float64

func value(p: GoodF64): float64 = p.v
func bounds(p: GoodF64): HSlice[float64, float64] = p.lo .. p.hi
func wrapped(p: GoodF64): Wrapper[float64] = Wrapper[float64](val: p.v)
func wrappedBounds(p: GoodF64): HSlice[Wrapper[float64], Wrapper[float64]] =
  Wrapper[float64](val: p.lo) .. Wrapper[float64](val: p.hi)
func fbounds(p: GoodF64): HSlice[float64, float64] = p.lo .. p.hi
func ibounds(p: GoodF64): HSlice[int, int] = 0 .. 4
func sliceBounds(p: GoodF64): Slice[float32] = 1.0'f32 .. 3.5'f32
func tag(p: GoodF64): string = "ok"

func value(p: GoodF32): float32 = p.v
func bounds(p: GoodF32): HSlice[float32, float32] = p.lo .. p.hi

func value(p: BadBounds): float64 = p.v
func bounds(p: BadBounds): HSlice[int, int] = 0 .. 1
func wrapped(p: BadBounds): Wrapper[int] = Wrapper[int](val: 1)

func bounds(p: MixedBounds): HSlice[float64, int] = 1.0 .. 4
func wrappedBounds(p: WrongWrapper): HSlice[OtherWrapper[float64], OtherWrapper[float64]] =
  OtherWrapper[float64](val: 0.0) .. OtherWrapper[float64](val: 1.0)

func value(p: MissingTag): float64 = p.v
func bounds(p: MissingTag): HSlice[float64, float64] = 0.0 .. 1.0

proc spanConcrete[S](c: CursorConcrete[S]): float64 =
  bounds(c).b - bounds(c).a

proc spanDepSlice[S](c: CursorDepSlice[S]): S =
  bounds(c).b - bounds(c).a

proc spanTwoHop[S](c: CursorTwoHop[S]): S =
  bounds(c).b - bounds(c).a

proc spanNested[S](c: CursorNested[S]): S =
  wrappedBounds(c).b.val - wrappedBounds(c).a.val

proc spanDual[S](c: CursorDualSlice[S]): (S, int) =
  (fbounds(c).b - fbounds(c).a, ibounds(c).b - ibounds(c).a)

proc spanReverse[S](c: CursorReverse[S]): S =
  sliceBounds(c).b - sliceBounds(c).a

proc spanSub[S](c: SubCursor[S]): (string, float64) =
  (tag(c), bounds(c).b - bounds(c).a)

type
  CursorHolder[P: CursorConcrete[float64]] = object
    cur: P

static:
  doAssert GoodF64 is CursorConcrete[float64]
  doAssert not (GoodF64 is CursorConcrete[float32])
  doAssert not (BadBounds is CursorConcrete[float64])
  doAssert GoodF64 is CursorQual[float64]
  doAssert not (BadBounds is CursorQual[float64])
  doAssert GoodF64 is CursorSlice[float64]
  doAssert not (BadBounds is CursorSlice[float64])
  doAssert GoodF64 is CursorWrapper[float64]
  doAssert not (BadBounds is CursorWrapper[float64])
  doAssert GoodF64 is CursorWrapperAlias[float64]
  doAssert not (BadBounds is CursorWrapperAlias[float64])
  doAssert GoodF64 is CursorDepHSlice[float64]
  doAssert GoodF32 is CursorDepHSlice[float32]
  doAssert not (GoodF32 is CursorDepHSlice[float64])
  doAssert not (BadBounds is CursorDepHSlice[float64])
  doAssert GoodF64 is CursorDepSlice[float64]
  doAssert GoodF32 is CursorDepSlice[float32]
  doAssert not (MixedBounds is CursorDepSlice[float64])
  doAssert not (MixedBounds is CursorDepSlice[int])
  doAssert GoodF64 is CursorTwoHop[float64]
  doAssert GoodF64 is CursorNested[float64]
  doAssert not (WrongWrapper is CursorNested[float64])
  doAssert GoodF64 is CursorDualSlice[float64]
  doAssert not (GoodF64 is CursorDualSlice[int])
  doAssert GoodF64 is CursorReverse[float32]
  doAssert not (GoodF64 is CursorReverse[float64])
  doAssert GoodF64 is SubCursor[float64]
  doAssert not (MissingTag is SubCursor[float64])
  doAssert GoodF64 is SubCursorF64
  doAssert not (MissingTag is SubCursorF64)

proc runAll(): (float64, float32, float64, float64, float64, int, float32, string) =
  let g64 = GoodF64(v: 2.5, lo: 1.0, hi: 5.0)
  let g32 = GoodF32(v: 1.5'f32, lo: 0.5'f32, hi: 3.5'f32)
  let h = CursorHolder[GoodF64](cur: g64)
  let (d1, d2) = spanDual(g64)
  let (lbl, _) = spanSub(g64)
  (spanConcrete(h.cur), spanDepSlice(g32), spanTwoHop(g64), spanNested(g64),
   d1, d2, spanReverse(g64), lbl)

const ctRes = runAll()
static:
  doAssert ctRes == (4.0, 3.0'f32, 4.0, 4.0, 4.0, 4, 2.5'f32, "ok")
doAssert runAll() == (4.0, 3.0'f32, 4.0, 4.0, 4.0, 4, 2.5'f32, "ok")
