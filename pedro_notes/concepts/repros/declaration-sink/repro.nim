type
  Token = object
    id: int
proc `=copy`(dest: var Token; src: Token) {.error: "Token cannot copy".}
type
  Consuming = object
  Borrowing = object
proc accept(x: Consuming; token: sink Token) = discard
proc accept(x: Borrowing; token: Token) = discard
type
  SinkDecl = concept
    proc accept(x: Self; token: sink Token)
  ValueDecl = concept
    proc accept(x: Self; token: Token)
  SinkSignature = concept x
    block:
      let operation: proc(x: type(x); token: sink Token) {.nimcall.} = accept
  ValueSignature = concept x
    block:
      let operation: proc(x: type(x); token: Token) {.nimcall.} = accept
static:
  echo "sink declaration: ", Consuming is SinkDecl, " / ", Borrowing is SinkDecl
  echo "value declaration: ", Consuming is ValueDecl, " / ", Borrowing is ValueDecl
  echo "sink proc type: ", Consuming is SinkSignature, " / ", Borrowing is SinkSignature
  echo "value proc type: ", Consuming is ValueSignature, " / ", Borrowing is ValueSignature
