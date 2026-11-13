## Select each case separately because the expected rejection aborts compilation.
type Buffer[Size: static[Positive]] = object
  data: array[Size, byte]

proc size[Size: static[Positive]](buffer: Buffer[Size]): int = Size

when defined(explicitParameter):
  var buffer: Buffer[4]
  echo size[4](buffer)
elif defined(typedConstruction):
  var buffer: Buffer[Positive(4)]
  echo size(buffer)
elif defined(typeEquality):
  static:
    echo "literal vs explicitly typed construction: ", Buffer[4] is Buffer[Positive(4)]
  var left: Buffer[4]
  var right: Buffer[Positive(4)]
  left = right
  right = left
  echo "bidirectional assignment accepted"
else:
  var buffer: Buffer[4]
  echo size(buffer)
