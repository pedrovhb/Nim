## Distinguish a foreign allocation from a pointer into VM-owned string data.
proc cStrerror(number: cint): cstring
  {.importc: "strerror", header: "<string.h>".}
proc cStrlen(text: cstring): csize_t
  {.importc: "strlen", header: "<string.h>".}
proc cStrchr(text: cstring; needle: cint): cstring
  {.importc: "strchr", header: "<string.h>".}

proc observe() =
  let external = cStrerror(2)
  let insideVm = cStrchr("prefix:vm".cstring, cint(ord(':')))
  let absent = cStrchr("prefix:vm".cstring, cint(ord('!')))
  echo "external native=", cStrlen(external), " vm=", external.len,
    " text=", $external
  echo "inside native=", cStrlen(insideVm), " vm=", insideVm.len,
    " text=", $insideVm
  echo "null=", absent == nil, " vm=", absent.len, " text=", $absent
  when defined(readExternalByte):
    echo "external first byte=", external[0]

static:
  echo "compile-time"
  observe()
echo "runtime"
observe()
