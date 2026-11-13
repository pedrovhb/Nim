var globalLog: seq[int]

type Message = object
  id: int

proc `=destroy`(message: Message) =
  when defined(raisingDestructor):
    if message.id != 0:
      raise newException(ValueError, "destructor failure")
  else:
    if message.id != 0:
      globalLog.add message.id

proc closeOnThread(channel: ptr Channel[Message]) {.thread.} =
  channel[].close()

# Keep the generic closer reachable during code generation. No thread is run.
var channel: Channel[Message]
channel.open()
closeOnThread(addr channel)
