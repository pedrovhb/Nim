discard """
  cmd: "nim check --hints:off $options $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
tnimcheck_repeated.nim(17, 11) Error: '=dup' is not available for type <sink Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 'x'; another read is done here: tnimcheck_repeated.nim(18, 11); routine: twice; Token is move-only
'''
"""

type Token = object
  active: bool

proc `=copy`(dst: var Token, src: Token) {.error: "Token is move-only".}
proc consume(t: sink Token) = discard t.active

proc twice[T](x: sink T) =
  consume(x)
  consume(x)

# Each reference reaches the same instantiation. Check its body exactly once.
proc first() = twice(Token())
proc second() = twice(Token())
first()
second()
twice(Token())
