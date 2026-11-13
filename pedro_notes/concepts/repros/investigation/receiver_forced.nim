type
  Mutable = object
    field: int
  Value = object
    field: int
proc touch(x: var Mutable) = inc x.field
proc touch(x: Value) = discard
proc slot(x: var Mutable): var int = x.field
proc slot(x: var Value): int = x.field
proc needVar(x: var int) = discard
type
  ImmutableCall = concept x
    touch(x)
  MutableCall = concept var x
    touch(x)
  Borrow = concept var x
    needVar(slot(x))
static:
  echo "immutable call: ", Mutable is ImmutableCall, " / ", Value is ImmutableCall
  echo "mutable call: ", Mutable is MutableCall, " / ", Value is MutableCall
  echo "borrow usable: ", Mutable is Borrow, " / ", Value is Borrow

proc requireConcept(x: MutableCall) = discard
requireConcept(Value())
