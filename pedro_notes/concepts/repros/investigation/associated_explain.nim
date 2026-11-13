import std/options
type
  Reader[Item] {.explain.} = concept var reader
    reader.take() is Option[Item]
  Queue = object
    remaining: int
proc take(queue: var Queue): Option[int] =
  if queue.remaining > 0:
    dec queue.remaining
    some(queue.remaining)
  else:
    none(int)
proc drain[Item; Input: Reader[Item]](input: var Input): seq[Item] =
  while true:
    let item = input.take()
    if item.isNone: break
    result.add item.get()
var queue = Queue(remaining: 3)
echo drain(queue)
echo drain(queue)
