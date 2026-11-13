type Clean = object
proc act(x: Clean): int {.raises: [], noSideEffect, gcsafe.} = 1
proc helper[T](operation: proc(x: T): int {.nimcall, raises: [].}) = discard
proc helperArg[T](t: typedesc[T]; operation: proc(x: T): int {.nimcall, raises: [].}) = discard
type
  ExplicitType = concept type T
    helper[T](act)
  ValueType = concept x
    helper[type(x)](act)
  TypeArgument = concept type T
    helperArg(T, act)
static:
  echo "explicit type: ", Clean is ExplicitType
  echo "typeof value: ", Clean is ValueType
  echo "typedesc argument: ", Clean is TypeArgument
