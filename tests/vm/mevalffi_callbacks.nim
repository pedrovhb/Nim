## Compile-time and runtime FFI callback smoke test using standard libc `qsort`.

type
  QsortCmp = proc(a, b: pointer): cint {.cdecl.}

proc c_qsort(base: pointer; nmemb, size: csize_t; cmp: QsortCmp) {.
  importc: "qsort", header: "<stdlib.h>".}

proc cmpAsc(a, b: pointer): cint {.cdecl.} =
  let x = cast[ptr cint](a)[]
  let y = cast[ptr cint](b)[]
  if x < y: -1'i32 elif x > y: 1'i32 else: 0'i32

proc cmpDesc(a, b: pointer): cint {.cdecl.} =
  -cmpAsc(a, b)

proc sortDemo(): array[6, cint] =
  var data = [31'i32, -5, 12, 0, -5, 99]
  c_qsort(addr data[0], csize_t(data.len), csize_t(sizeof(cint)), cmpAsc)
  doAssert data == [-5'i32, -5, 0, 12, 31, 99]
  var cmp: QsortCmp = cmpDesc
  c_qsort(addr data[0], csize_t(data.len), csize_t(sizeof(cint)), cmp)
  doAssert data == [99'i32, 31, 12, 0, -5, -5]
  result = data

const ctSorted = sortDemo()
static:
  echo "qsort:", ctSorted
let rtSorted = sortDemo()
doAssert ctSorted == rtSorted
