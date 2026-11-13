proc cStrerror(number: cint): cstring
  {.importc: "strerror", header: "<string.h>".}

proc cStrlen(text: cstring): csize_t
  {.importc: "strlen", header: "<string.h>".}

proc observe(): tuple[isNil: bool, nativeLength: csize_t, nimLength: int, text: string] =
  let foreign = cStrerror(2)
  (foreign == nil, cStrlen(foreign), foreign.len, $foreign)

static:
  echo "compile-time: ", observe()
echo "runtime:      ", observe()
