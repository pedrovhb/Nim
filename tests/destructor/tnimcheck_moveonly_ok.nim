discard """
  cmd: "nim check $options $file"
  action: "compile"
"""

type
  Token = object
    active: bool

proc `=copy`(dst: var Token, src: Token) {.error: "Token is move-only".}

proc consume(t: sink Token) =
  discard t.active

var gTok = Token(active: true)

proc good() =
  var t = Token(active: true)
  consume(ensureMove(t))
  consume(move(gTok))

good()
