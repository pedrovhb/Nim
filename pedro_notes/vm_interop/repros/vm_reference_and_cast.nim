## Reproduce manual restrictions that disagree with the pinned compiler.
type Cell = ref object
  value: int

proc buildValue(): int =
  let cell = Cell(value: 41)
  inc cell.value
  cell.value

const referenceResult = buildValue()
const floatBits = cast[uint32](1.0'f32)

static:
  echo "compile-time ref object = ", referenceResult
  echo "compile-time float cast = ", floatBits
