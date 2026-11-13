import std/options
type
  Reader[Item] = concept var reader
    reader.take() is Option[Item]
  Queue = object
proc take(queue: var Queue): Option[int] = none(int)
proc direct[Item](input: var Reader[Item]): Item = default(Item)
proc named[Item; Input: Reader[Item]](input: var Input): Item = default(Item)
proc fixed[Input: Reader[int]](input: var Input): int = 0
var queue: Queue
static:
  echo "direct inferred: ", compiles(direct(queue))
  echo "named inferred: ", compiles(named(queue))
  echo "named explicit: ", compiles(named[int, Queue](queue))
  echo "fixed named: ", compiles(fixed(queue))
  echo "membership explicit: ", Queue is Reader[int]
