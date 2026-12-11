discard """
  cmd: "nim check --hints:off $options $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
terror_global_moveonly.nim(35, 11) Error: '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because 'gVar' is a global and cannot be moved implicitly; use 'move(gVar)' explicitly; routine: testGlobalVar; Token cannot be copied
terror_global_moveonly.nim(38, 11) Error: '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because 'gLet' is a global and cannot be moved implicitly; routine: testGlobalLet; Token cannot be copied
terror_global_moveonly.nim(41, 7) Error: '=destroy' is not available for type <MustUse>; routine: testCustomDestroy; Must consume before scope exit
'''
"""

type
  Token = object
    active: bool
  MustUse = object
    x: int

proc `=copy`(dst: var Token, src: Token) {.error: "Token cannot be copied".}
proc `=destroy`(m: MustUse) {.error: "Must consume before scope exit".}

proc consume(t: sink Token) =
  discard t.active

proc sinkStr(s: sink string) =
  discard s

var gVar = Token(active: true)
let gLet = Token(active: true)

proc testGlobalVar() =
  # Force an earlier copyable variable to set otherUsage; it must NOT leak onto gVar.
  var s = "hello"
  sinkStr(s)
  discard s
  consume(gVar)

proc testGlobalLet() =
  consume(gLet)

proc testCustomDestroy() =
  var m = MustUse(x: 1)
  discard m.x

testGlobalVar()
testGlobalLet()
testCustomDestroy()
