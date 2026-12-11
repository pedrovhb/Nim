discard """
  cmd: "nim c --hints:off $options $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
terror_closure_moveonly.nim(22, 11) Error: '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because ':env.t' is captured by a closure environment and cannot be moved; routine: main; Token cannot be copied
'''
"""

type
  Token = object
    active: bool

proc `=copy`(dst: var Token, src: Token) {.error: "Token cannot be copied".}

proc consume(t: sink Token) =
  discard t.active

proc main() =
  var t = Token(active: true)
  let fn = proc(): bool = t.active
  consume(t)
  discard fn()

main()
