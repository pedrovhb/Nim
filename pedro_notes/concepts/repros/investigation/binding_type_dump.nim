import std/macros
macro describeType(T: typedesc): untyped =
  error("requested type: " & T.getType.treeRepr)
type HasSeq[Item] = concept x
  describeType(seq[Item])
proc inspect(x: HasSeq[int]) = discard
inspect(@[1])
