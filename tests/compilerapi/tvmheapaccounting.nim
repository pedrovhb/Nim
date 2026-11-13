discard """
  output: "VM heap accounting passed"
  joinable: false
"""

import ../../compiler/vmmem

var memory: VmMemory
for size in [1, 127, 129, 32_768, 32_769, 65_545, 100_001]:
  let before = memory.bytesInUse
  let value = memory.heapAlloc(size)
  let allocated = memory.blockSize(value)
  doAssert allocated >= size
  doAssert memory.bytesInUse == before + allocated,
    "size=" & $size & " accounted=" & $(memory.bytesInUse - before) &
    " allocated=" & $allocated
  doAssert memory.heapDealloc(value)
  doAssert memory.bytesInUse == before

let first = memory.heapAlloc(32_769)
let second = memory.heapAlloc(65_545)
doAssert memory.bytesInUse == memory.blockSize(first) + memory.blockSize(second)
doAssert memory.heapDealloc(first)
doAssert memory.bytesInUse == memory.blockSize(second)
let grown = memory.heapRealloc(second, 100_001)
doAssert memory.bytesInUse == memory.blockSize(grown)
doAssert memory.heapDealloc(grown)
doAssert memory.bytesInUse == 0
memory.disposeMemory()
echo "VM heap accounting passed"
