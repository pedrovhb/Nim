discard """
  cmd: "nim check --hints:off $options $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
tnimcheck_moveonly.nim(24, 11) Error: '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; another read is done here: tnimcheck_moveonly.nim(25, 11); routine: badCalled; Token is move-only
tnimcheck_moveonly.nim(29, 11) Error: '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; another read is done here: tnimcheck_moveonly.nim(30, 11); routine: badUncalled; Token is move-only
tnimcheck_moveonly.nim(41, 11) Error: '=dup' is not available for type <sink Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 'x'; another read is done here: tnimcheck_moveonly.nim(42, 11); routine: badGeneric; Token is move-only
tnimcheck_moveonly.nim(36, 13) Error: '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because ':env.loc' is captured by a closure environment and cannot be moved; routine: inner; Token is move-only
'''
"""

type
  Token = object
    active: bool

proc `=copy`(dst: var Token, src: Token) {.error: "Token is move-only".}

proc consume(t: sink Token) =
  discard t.active

proc badCalled() =
  var t = Token(active: true)
  consume(t)
  consume(t)

proc badUncalled() =
  var t = Token(active: true)
  consume(t)
  consume(t)

proc outer() =
  proc inner() =
    var loc = Token(active: true)
    let fn = proc(): bool = loc.active
    consume(loc)
    discard fn()
  inner()

proc badGeneric[T](x: sink T) =
  consume(x)
  consume(x)

badCalled()
outer()
badGeneric(Token(active: true))
