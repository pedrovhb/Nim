## Source-grounded expansion of NIM-CHANNEL-001. No simultaneous channel users.
var destroyedCount = 0
var destroyedIds = 0

type Token = object
  id: int

proc `=destroy`(token: Token) =
  if token.id != 0:
    inc destroyedCount
    destroyedIds = destroyedIds or (1 shl token.id)
proc `=copy`(destination: var Token; source: Token) {.error.}

proc report(label: string; expected: int) =
  echo label, ": destroyed=", destroyedCount, " expected=", expected,
    " idMask=", destroyedIds
  destroyedCount = 0
  destroyedIds = 0

block:
  var channel: Channel[Token]
  channel.open()
  channel.close()
report("empty", 0)

block:
  var channel: Channel[Token]
  channel.open()
  channel.send(Token(id: 1))
  channel.close()
report("one pending", 1)

block:
  var channel: Channel[Token]
  channel.open()
  for id in 1..7:
    channel.send(Token(id: id))
  channel.close()
report("grown queue", 7)

block:
  var channel: Channel[Token]
  channel.open()
  for id in 1..4:
    channel.send(Token(id: id))
  block:
    let first = channel.recv()
    let second = channel.recv()
    echo "received before wrap: ", first.id, " ", second.id
  channel.send(Token(id: 5))
  channel.send(Token(id: 6))
  channel.close()
report("wrapped queue", 6)

block:
  var channel: Channel[Token]
  channel.open()
  channel.send(Token(id: 1))
  block:
    let received = channel.recv()
    echo "drained: ", received.id
  channel.close()
report("drained", 1)

block:
  var channel: Channel[Token]
  channel.open(1)
  channel.send(Token(id: 1))
  echo "second send accepted: ", channel.trySend(Token(id: 2))
  block:
    let received = channel.recv()
    echo "drained accepted token: ", received.id
  channel.close()
report("failed trySend plus explicit drain", 2)
