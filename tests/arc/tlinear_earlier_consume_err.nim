discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c --mm:orc; c --mm:arc"
"""

type
  Token = object
    id: int

proc `=copy`(dst: var Token, src: Token) {.error: "Token cannot be copied".}

proc consume(t: sink Token) {.raises: [].} =
  wasMoved(t)

proc moveThenDoubleRead() =
  var t = Token(id: 1)
  consume(move(t))
  consume(t) #[tt.Error
          ^ '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; another read is done here: tlinear_earlier_consume_err.nim(20, 12); earlier consuming read was here: tlinear_earlier_consume_err.nim(17, 16); routine: moveThenDoubleRead; Token cannot be copied]#
  discard t.id

proc threeConsumes() =
  var t = Token(id: 2)
  consume(t) #[tt.Error
          ^ '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; another read is done here: tlinear_earlier_consume_err.nim(26, 11); routine: threeConsumes; Token cannot be copied]#
  consume(t) #[tt.Error
          ^ '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; another read is done here: tlinear_earlier_consume_err.nim(28, 11); earlier consuming read was here: tlinear_earlier_consume_err.nim(24, 11); routine: threeConsumes; Token cannot be copied]#
  consume(t)

proc reassignResetsConsume() =
  var t = Token(id: 3)
  consume(move(t))
  t = Token(id: 4)
  consume(t) #[tt.Error
          ^ '=dup' is not available for type <Token>, which is inferred from unavailable '=copy'; requires a copy because it's not the last read of 't'; another read is done here: tlinear_earlier_consume_err.nim(36, 11); routine: reassignResetsConsume; Token cannot be copied]#
  consume(t)

moveThenDoubleRead()
threeConsumes()
reassignResetsConsume()
