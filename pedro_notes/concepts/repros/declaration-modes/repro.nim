type
  Mutable = object
    field: int
  Value = object
    field: int
proc touch(x: var Mutable) = inc x.field
proc touch(x: Value) = discard
proc slot(x: var Mutable): var int = x.field
proc slot(x: var Value): int = x.field

type
  TouchVar = concept
    proc touch(x: var Self)
  TouchVal = concept
    proc touch(x: Self)
  Borrow = concept
    proc slot(x: var Self): var int
  WriteSlot = concept var x
    slot(x) = 42
static:
  echo "var requirement: ", Mutable is TouchVar, " / ", Value is TouchVar
  echo "value requirement: ", Mutable is TouchVal, " / ", Value is TouchVal
  echo "var return: ", Mutable is Borrow, " / ", Value is Borrow
  echo "assignment: ", Mutable is WriteSlot, " / ", Value is WriteSlot
proc change[T: Borrow](x: var T) = slot(x) = 99
var x: Mutable
change(x)
echo "modified: ", x.field
