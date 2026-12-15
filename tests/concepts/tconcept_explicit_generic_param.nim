discard """
  targets: "c"
"""

import std/options

# Regression test: explicit concrete generic arguments to old-style expression
# concepts must bind as ordinary type symbols rather than nested typedesc[T].

type
  HasSeq[Item] = concept x
    x is seq[Item]

  HasNested[Item] = concept x
    x is seq[Option[Item]]

  HasArr[Item] = concept x
    x is array[2, Item]

  HasTuple[A, B] = concept x
    x is (A, B)

  HasSamePair[T] = concept x
    x.a is T
    x.b is T

  Box[T] = object
    val: T

  HasBox[Item] = concept x
    x is Box[Item]

  UsesTypeExpr[Item] = concept x
    sizeof(x) == sizeof(Item)
    x is Item

  FixedSeqInt = HasSeq[int]
  FixedTupleIntStr = HasTuple[int, string]
  PartialTupleInt[B] = HasTuple[int, B]

  SameIntPair = object
    a, b: int

  MixedPair = object
    a: int
    b: string

  TypeHolder[T] = concept type x
    x is T

proc acceptFixedSeq(x: HasSeq[int]): int = x.len
proc acceptInferredSeq[T](x: HasSeq[T]): T = x[0]
proc acceptFixedAlias(x: FixedSeqInt): int = x.len
proc acceptBox[T](x: HasBox[T]): T = x.val
proc acceptBoxInt(x: HasBox[int]): int = x.val
proc acceptPartial[B](x: HasTuple[int, B]): B = x[1]

static:
  # Direct explicit and inferred seq[Item]
  doAssert seq[int] is HasSeq[int]
  doAssert not (seq[string] is HasSeq[int])
  doAssert seq[int] is HasSeq
  doAssert seq[int] is FixedSeqInt
  doAssert not (seq[string] is FixedSeqInt)

  # Nested generic containers
  doAssert seq[Option[int]] is HasNested[int]
  doAssert not (seq[Option[string]] is HasNested[int])
  doAssert seq[Option[int]] is HasNested

  # Array and tuple containers
  doAssert array[2, int] is HasArr[int]
  doAssert not (array[2, float] is HasArr[int])
  doAssert (int, string) is HasTuple[int, string]
  doAssert not ((int, float) is HasTuple[int, string])
  doAssert (int, string) is FixedTupleIntStr
  doAssert (int, string) is HasTuple

  # User generic container
  doAssert Box[int] is HasBox[int]
  doAssert not (Box[string] is HasBox[int])
  doAssert Box[int] is HasBox

  # Shared associated parameter across multiple fields
  doAssert SameIntPair is HasSamePair[int]
  doAssert not (SameIntPair is HasSamePair[string])
  doAssert SameIntPair is HasSamePair
  doAssert not (MixedPair is HasSamePair[int])
  doAssert not (MixedPair is HasSamePair)

  # Concrete parameter used in expression position (sizeof(Item))
  doAssert int is UsesTypeExpr[int]
  doAssert not (int8 is UsesTypeExpr[int])

  # Explicit typedesc concept requirement
  doAssert int is TypeHolder[int]
  doAssert not (string is TypeHolder[int])

doAssert acceptFixedSeq(@[1, 2, 3]) == 3
doAssert acceptInferredSeq(@[10, 20]) == 10
doAssert acceptFixedAlias(@[7, 8]) == 2
doAssert acceptBox(Box[string](val: "ok")) == "ok"
doAssert acceptBoxInt(Box[int](val: 99)) == 99
doAssert acceptPartial((1, "hi")) == "hi"
doAssert not compiles(acceptFixedSeq(@["a"]))
doAssert not compiles(acceptBoxInt(Box[string](val: "no")))
