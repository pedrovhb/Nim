discard """
  action: compile
  matrix: "--mm:arc; --mm:orc"
  cmd: "nim c --threads:on $options $file"
"""

var globalLog: seq[int]

type Message = object
  id: int

proc `=destroy`(message: Message) =
  if message.id != 0:
    globalLog.add message.id

static:
  doAssert not compiles(block:
    var channel: Channel[Message]
    channel.close())
