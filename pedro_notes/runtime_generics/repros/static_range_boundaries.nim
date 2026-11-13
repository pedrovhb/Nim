## Isolate value-range validation from array sizes and generic body behavior.
type
  Small = range[2..4]
  Marker[Value: static[Small]] = object
    unused: byte

when defined(normalParameter):
  proc consume(value: Small) = echo value
  consume(5)
elif defined(staticParameter):
  proc consume(value: static[Small]) = echo value
  consume(5)
elif defined(explicitProcGeneric):
  proc consume[Value: static[Small]]() = echo Value
  consume[5]()
elif defined(explicitConversion):
  var marker: Marker[Small(5)]
  echo sizeof(marker)
elif defined(lowerBound):
  var marker: Marker[1]
  echo "accepted below lower bound, bytes=", sizeof(marker)
elif defined(validLowerBound):
  var marker: Marker[2]
  echo "valid lower bound, bytes=", sizeof(marker)
elif defined(validUpperBound):
  var marker: Marker[4]
  echo "valid upper bound, bytes=", sizeof(marker)
else:
  var marker: Marker[5]
  echo "accepted above upper bound, bytes=", sizeof(marker)
