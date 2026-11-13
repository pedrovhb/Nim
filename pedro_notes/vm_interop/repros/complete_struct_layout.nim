## Documentation reproducer: same-size field-order mismatch escapes ABI size checking.
import std/os
const layoutHeader = currentSourcePath.parentDir / "layout.h"
type Pair {.importc, header: layoutHeader, completeStruct, bycopy.} = object
  right: uint16
  left: uint16
proc actualOffset(): csize_t {.importc: "pair_left_offset", header: layoutHeader.}
const assumedOffset = offsetof(Pair, left)
var pair: Pair
pair.left = 7
echo "field access works: ", pair.left
echo "Nim compile-time offset: ", assumedOffset
echo "C layout offset: ", actualOffset()
