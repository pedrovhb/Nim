discard """
  targets: "c cpp"
"""

# Regression test: old-style expression concepts must not leak cached
# sizeof/alignof/paddingAtEnd metadata across candidate matches.

type
  SmallVal = concept x
    sizeof(x) <= 8

  SmallValRev = concept x
    sizeof(x) <= 8

  SmallType = concept type T
    sizeof(T) <= 8

  SmallVar = concept var x
    sizeof(typeof(x)) <= 8

  ByteAligned = concept x
    alignof(x) == 1

  ByteAlignedRev = concept x
    alignof(x) == 1

  SmallTupleWrap = concept x
    sizeof(tuple[first: typeof(x), second: typeof(x)]) <= 16

  SmallArrayWrap = concept x
    sizeof(array[2, typeof(x)]) <= 16

  Pair[T] = object
    a, b: T

  SmallGenericWrap = concept x
    sizeof(Pair[typeof(x)]) <= 16

  NestedSmall = concept x
    sizeof(x) <= 24
    x.inner is SmallVal
    sizeof(x) <= 24

  SmallRec = concept x
    sizeof(x) <= 16

  RecOuter = concept x
    sizeof(x) <= 32
    x.child is SmallRec
    sizeof(x) <= 32

  A8 = array[8, byte]
  B16 = array[16, byte]
  Align1 = array[3, byte]
  Align8 = array[3, uint64]

  WrapGood = object
    inner: A8
    pad: array[8, byte]

  WrapBadInner = object
    inner: B16
    pad: array[4, byte]

  WrapBadOuter = object
    inner: A8
    pad: array[24, byte]

  OuterGood = object
    child: A8
    extra: array[16, byte]

  OuterBadChild = object
    child: array[24, byte]

static:
  # Forward order (small then large) and alternating
  doAssert A8 is SmallVal
  doAssert not (B16 is SmallVal)
  doAssert A8 is SmallVal
  doAssert not (B16 is SmallVal)

  # Reverse order (large then small)
  doAssert not (B16 is SmallValRev)
  doAssert A8 is SmallValRev
  doAssert not (B16 is SmallValRev)

  # concept type T
  doAssert A8 is SmallType
  doAssert not (B16 is SmallType)
  doAssert A8 is SmallType

  # concept var x
  doAssert A8 is SmallVar
  doAssert not (B16 is SmallVar)
  doAssert A8 is SmallVar

  # alignof forward and reverse
  doAssert Align1 is ByteAligned
  doAssert not (Align8 is ByteAligned)
  doAssert Align1 is ByteAligned

  doAssert not (Align8 is ByteAlignedRev)
  doAssert Align1 is ByteAlignedRev

  # Derived composite wrappers: tuple, array, generic object
  doAssert A8 is SmallTupleWrap
  doAssert not (B16 is SmallTupleWrap)
  doAssert A8 is SmallTupleWrap

  doAssert A8 is SmallArrayWrap
  doAssert not (B16 is SmallArrayWrap)
  doAssert A8 is SmallArrayWrap

  doAssert A8 is SmallGenericWrap
  doAssert not (B16 is SmallGenericWrap)
  doAssert A8 is SmallGenericWrap

  # Nested concept checks must preserve outer candidate layout
  doAssert WrapGood is NestedSmall
  doAssert not (WrapBadInner is NestedSmall)
  doAssert not (WrapBadOuter is NestedSmall)
  doAssert WrapGood is NestedSmall

  doAssert OuterGood is RecOuter
  doAssert not (OuterBadChild is RecOuter)
  doAssert OuterGood is RecOuter
