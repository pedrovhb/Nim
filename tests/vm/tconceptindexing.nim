type
  HasSeq[T] = concept x
    x is seq[T]
  HasArray[T] = concept x
    x is array[3..4, T]
  HasPair[A, B] = concept x
    x is (A, B)
  StringLike = concept x
    x[0] is char

proc first[T](x: HasSeq[T]): T = x[0]
proc setFirst[T](x: var HasSeq[T]; value: T) = x[0] = value
proc atLow[T](x: HasArray[T]): T = x[3]
proc second[A, B](x: HasPair[A, B]): B = x[1]
proc firstChar(x: StringLike): char = x[0]

proc test() =
  var s = @[10, 20]
  doAssert first(s) == 10
  setFirst(s, 42)
  doAssert s == @[42, 20]
  let a: array[3..4, int] = [7, 8]
  doAssert atLow(a) == 7
  doAssert second((1, "ok")) == "ok"
  doAssert firstChar("abc") == 'a'

static: test()
test()
