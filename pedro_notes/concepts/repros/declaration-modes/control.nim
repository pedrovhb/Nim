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
  MutableSignature = concept x
    block:
      let operation: proc(x: var type(x)) {.nimcall.} = touch
  BorrowSignature = concept x
    block:
      let operation: proc(x: var type(x)): var int {.nimcall.} = slot
static:
  echo "var input proc: ", Mutable is MutableSignature, " / ", Value is MutableSignature
  echo "var result proc: ", Mutable is BorrowSignature, " / ", Value is BorrowSignature
