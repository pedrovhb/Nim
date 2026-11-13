import std/macros

type Buffer[Size: static[Positive]] = object
  data: array[Size, byte]

macro inspectType(argument: typedesc): untyped =
  echo "input: ", argument.repr
  echo "getTypeInst: ", argument.getTypeInst.treeRepr
  let typeArgument = argument.getTypeInst[1][1]
  echo "static argument type: ", typeArgument.getTypeInst.repr
  result = newStmtList()

when defined(zeroValue):
  var buffer: Buffer[0]
  echo "accepted zero, bytes=", sizeof(buffer)
elif defined(negativeValue):
  type Marker[Value: static[Positive]] = object
    unused: byte
  var marker: Marker[-1]
  echo "accepted negative, bytes=", sizeof(marker)
else:
  inspectType(Buffer[4])
  inspectType(Buffer[Positive(4)])
