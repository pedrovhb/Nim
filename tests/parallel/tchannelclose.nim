discard """
  matrix: "--mm:arc; --mm:orc"
  cmd: "nim c --threads:on $options $file"
"""

var destroyed: array[16, int]

type Token = object
  id: int

proc `=destroy`(token: Token) =
  if token.id != 0:
    inc destroyed[token.id]

proc `=copy`(destination: var Token; source: Token) {.error.}

proc expectDestroyed(ids: openArray[int]) =
  var expected: array[16, int]
  for id in ids:
    inc expected[id]
  doAssert destroyed == expected
  destroyed = default(typeof(destroyed))

block: # Empty channels have no messages to destroy.
  var channel: Channel[Token]
  channel.open()
  channel.close()
  expectDestroyed([])

block:
  var channel: Channel[Token]
  channel.open()
  channel.send(Token(id: 1))
  channel.close()
  expectDestroyed([1])

block: # Grow through several buffer capacities.
  var channel: Channel[Token]
  channel.open()
  for id in 1..7:
    channel.send(Token(id: id))
  channel.close()
  expectDestroyed([1, 2, 3, 4, 5, 6, 7])

block: # Wrapped live entries coexist with already-consumed slots.
  var channel: Channel[Token]
  channel.open()
  for id in 1..4:
    channel.send(Token(id: id))
  block:
    let first = channel.recv()
    let second = channel.recv()
    doAssert (first.id, second.id) == (1, 2)
  channel.send(Token(id: 5))
  channel.send(Token(id: 6))
  channel.close()
  expectDestroyed([1, 2, 3, 4, 5, 6])

block: # Grow after the ring has wrapped.
  var channel: Channel[Token]
  channel.open()
  for id in 1..4:
    channel.send(Token(id: id))
  block:
    let first = channel.recv()
    let second = channel.recv()
    doAssert (first.id, second.id) == (1, 2)
  for id in 5..7:
    channel.send(Token(id: id))
  channel.close()
  expectDestroyed([1, 2, 3, 4, 5, 6, 7])

block: # Closing a drained channel must not destroy stale slots again.
  var channel: Channel[Token]
  channel.open()
  channel.send(Token(id: 1))
  block:
    let received = channel.recv()
    doAssert received.id == 1
  channel.close()
  expectDestroyed([1])

block: # A failed send leaves its value owned by the sender.
  var channel: Channel[Token]
  channel.open(1)
  channel.send(Token(id: 1))
  doAssert not channel.trySend(Token(id: 2))
  doAssert destroyed[2] == 1
  channel.close()
  expectDestroyed([1, 2])

block: # Generated destruction must traverse managed, nested payloads.
  type Payload = ref object
    tokens: seq[Token]
    text: string

  var channel: Channel[Payload]
  channel.open()
  channel.send(Payload(tokens: @[Token(id: 1), Token(id: 2)],
                       text: newString(64)))
  channel.send(Payload(tokens: @[Token(id: 3)], text: newString(128)))
  channel.close()
  expectDestroyed([1, 2, 3])

block: # Required initialization and nonzero field defaults are supported.
  type Payload {.requiresInit.} = object
    stamp: int = 9
    token: Token

  var channel: Channel[Payload]
  channel.open()
  channel.send(Payload(token: Token(id: 1)))
  channel.close()
  expectDestroyed([1])
