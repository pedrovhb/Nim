discard """
  action: compile
"""

type
  Good = object
    value: int
  Bad = object

proc inspect[T](x: T) =
  discard x.value
  when T is Good:
    # Both objects hash to the same bucket. Removing the failed instance must
    # leave the outer instance available to the recursive call.
    discard compiles(inspect(Bad()))
    if x.value > 0: inspect(Good(value: x.value - 1))

static:
  doAssert compiles(inspect(Good()))
  doAssert not compiles(inspect(Bad()))
  # An inner check must not make the same invalid call succeed in its parent.
  doAssert not compiles(block:
    discard compiles(inspect(Bad()))
    inspect(Bad()))
