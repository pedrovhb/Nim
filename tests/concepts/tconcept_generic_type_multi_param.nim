discard """
  targets: "c cpp"
"""

# Verify independent concept and typeclass constraint binding across multiple
# generic parameters of generic object/distinct/tuple types.

type
  Measurable = concept
    func measure(x: Self): float64

  ExprMeasurable = concept x
    measure(x) is float64

  Alpha = object
    a: float64

  Beta = object
    b: float64

  NotMeasurable = object
    x: int

  Box[T] = object
    val: T

func measure(x: Alpha): float64 = x.a
func measure(x: Beta): float64 = x.b * 2.0

type
  PairComma[A, B: Measurable] = object
    first: A
    second: B

  PairSep[A: Measurable, B: Measurable] = object
    first: A
    second: B

  PairSemi[A: Measurable; B: Measurable] = object
    first: A
    second: B

  ExprPairComma[A, B: ExprMeasurable] = object
    first: A
    second: B

  ExprPairSep[A: ExprMeasurable, B: ExprMeasurable] = object
    first: A
    second: B

  IntPair[A, B: SomeInteger] = object
    first: A
    second: B

  BoxPair[A, B: Box] = object
    first: A
    second: B

  # Also test parameterized concept constraints on distinct params
  ScalarSource[S] = concept
    func readScalar(x: Self): S

  SrcA = object
    v: float64
  SrcB = object
    v: float64
  SrcI = object
    v: int

  DualSource[A, B: ScalarSource[float64]] = object
    a: A
    b: B

func readScalar(x: SrcA): float64 = x.v
func readScalar(x: SrcB): float64 = x.v + 1.0
func readScalar(x: SrcI): int = x.v

func total[A, B: Measurable](p: PairComma[A, B]): float64 =
  measure(p.first) + measure(p.second)

func runAll(): float64 =
  let p1 = PairComma[Alpha, Beta](first: Alpha(a: 1.5), second: Beta(b: 2.0))
  let p2 = PairSep[Alpha, Beta](first: Alpha(a: 1.5), second: Beta(b: 2.0))
  let p3 = PairSemi[Alpha, Beta](first: Alpha(a: 1.5), second: Beta(b: 2.0))
  let p4 = ExprPairComma[Alpha, Beta](first: Alpha(a: 1.5), second: Beta(b: 2.0))
  let p5 = ExprPairSep[Alpha, Beta](first: Alpha(a: 1.5), second: Beta(b: 2.0))
  let pi = IntPair[int, int32](first: 3, second: 4'i32)
  let pb = BoxPair[Box[int], Box[string]](first: Box[int](val: 7), second: Box[string](val: "ok"))
  let pd = DualSource[SrcA, SrcB](a: SrcA(v: 2.0), b: SrcB(v: 3.0))
  doAssert measure(p2.first) + measure(p2.second) == 5.5
  doAssert measure(p3.first) + measure(p3.second) == 5.5
  doAssert measure(p4.first) + measure(p4.second) == 5.5
  doAssert measure(p5.first) + measure(p5.second) == 5.5
  doAssert pi.first + int(pi.second) == 7
  doAssert pb.first.val == 7 and pb.second.val == "ok"
  doAssert readScalar(pd.a) + readScalar(pd.b) == 6.0
  result = total(p1)

static:
  doAssert compiles(PairComma[Alpha, Alpha])
  doAssert compiles(PairComma[Alpha, Beta])
  doAssert compiles(PairSep[Alpha, Beta])
  doAssert compiles(PairSemi[Alpha, Beta])
  doAssert compiles(ExprPairComma[Alpha, Beta])
  doAssert compiles(ExprPairSep[Alpha, Beta])
  doAssert compiles(IntPair[int, int32])
  doAssert compiles(BoxPair[Box[int], Box[string]])
  doAssert compiles(DualSource[SrcA, SrcB])
  # Negative checks: non-conforming types must still be rejected
  doAssert not compiles(PairComma[Alpha, NotMeasurable])
  doAssert not compiles(PairComma[NotMeasurable, Beta])
  doAssert not compiles(IntPair[int, float])
  doAssert not compiles(BoxPair[Box[int], Alpha])
  doAssert not compiles(DualSource[SrcA, SrcI])

const ctVal = runAll()
static:
  doAssert ctVal == 5.5
doAssert runAll() == 5.5
