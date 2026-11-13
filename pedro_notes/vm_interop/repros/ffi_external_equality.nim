## Two distinct nonempty foreign strings collapse to the same VM text value.
proc cStrerror(number: cint): cstring
  {.importc: "strerror", header: "<string.h>".}
proc cStrcmp(left, right: cstring): cint
  {.importc: "strcmp", header: "<string.h>".}

proc observe(): tuple[nativeDifferent, nimEqual: bool] =
  let missing = cStrerror(2)
  let denied = cStrerror(13)
  (cStrcmp(missing, denied) != 0, missing == denied)

static:
  echo "compile-time: ", observe()
echo "runtime:      ", observe()
