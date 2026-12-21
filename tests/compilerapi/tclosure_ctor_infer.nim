discard """
  output: "closure ctor inference passed"
  joinable: false
  matrix: "--mm:orc; --mm:refc"
"""

import std/macros
import ../../compiler/[options, pathutils]

type
  Cb = proc(x: int): int {.closure, gcsafe.}

  Holder = object
    single: Cb
    list: seq[Cb]
    fixed: array[2, Cb]

macro hasDirectClosureLambda(x: typed): bool =
  ## Verifies that the first field value in an object constructor is a direct
  ## nkLambda (not wrapped in nkHiddenStdConv from ccNimCall -> ccClosure).
  if x.kind == nnkObjConstr and x.len >= 2 and x[1].kind == nnkExprColonExpr:
    let val = x[1][1]
    result = newLit(val.kind == nnkLambda)
  else:
    result = newLit(false)

# 1. Direct non-capturing anonymous proc literal in SourceProvider({...}) without {.closure.}
proc makeNonCapturingProvider(): SourceProvider =
  result = SourceProvider(
    exists: proc(path: AbsoluteFile): bool {.gcsafe.} =
      path.string.len > 0,
    read: proc(path: AbsoluteFile): string {.gcsafe.} =
      "content:" & path.string,
    canonicalize: proc(path: AbsoluteFile): AbsoluteFile {.gcsafe.} =
      AbsoluteFile(path.string),
    listFiles: proc(directory: AbsoluteDir): seq[AbsoluteFile] {.gcsafe.} =
      @[AbsoluteFile(directory.string & "/a.nim")]
  )

let sp = makeNonCapturingProvider()
doAssert sp.exists(AbsoluteFile("/virt/a.nim"))
doAssert sp.read(AbsoluteFile("/virt/a.nim")) == "content:/virt/a.nim"
doAssert sp.canonicalize(AbsoluteFile("/virt/a.nim")).string == "/virt/a.nim"
doAssert sp.listFiles(AbsoluteDir("/virt")).len == 1

# 2. Direct non-capturing lambda adopts {.closure.} directly (no HiddenStdConv wrapper)
static:
  doAssert hasDirectClosureLambda(Holder(single: proc(x: int): int {.gcsafe.} = x + 1))
  # Explicit {.nimcall.} preserves its explicit calling convention (not rewritten to closure)
  doAssert not hasDirectClosureLambda(Holder(single: proc(x: int): int {.nimcall, gcsafe.} = x + 1))

# 3. Non-capturing lambdas inside invariant container fields (seq[Cb], array[2, Cb])
#    previously failed with: Calling convention mismatch: got '{.nimcall.}', but expected '{.closure.}'
let cap = 10
let h = Holder(
  single: proc(x: int): int {.gcsafe.} = x + 1,
  list: @[
    proc(x: int): int {.gcsafe.} = x + 2,
    proc(x: int): int {.gcsafe.} = x + cap
  ],
  fixed: [
    proc(x: int): int {.gcsafe.} = x * 2,
    proc(x: int): int {.gcsafe.} = x * cap
  ]
)
doAssert h.single(5) == 6
doAssert h.list[0](5) == 7
doAssert h.list[1](5) == 15
doAssert h.fixed[0](5) == 10
doAssert h.fixed[1](5) == 50

# 4. Explicit incompatible calling conventions MUST STILL FAIL:
#    - explicit {.cdecl.} in a {.closure.} field
doAssert not compiles(Holder(single: proc(x: int): int {.cdecl, gcsafe.} = x + 1))
doAssert not compiles(SourceProvider(
  exists: proc(path: AbsoluteFile): bool {.cdecl, gcsafe.} = false,
  read: proc(path: AbsoluteFile): string {.gcsafe.} = "",
  canonicalize: proc(path: AbsoluteFile): AbsoluteFile {.gcsafe.} = path
))
#    - explicit {.nimcall.} does not silently adopt {.closure.} in invariant seq/array fields
doAssert not compiles(Holder(list: @[proc(x: int): int {.nimcall, gcsafe.} = x + 1]))
doAssert not compiles(Holder(fixed: [
  proc(x: int): int {.nimcall, gcsafe.} = x + 1,
  proc(x: int): int {.nimcall, gcsafe.} = x + 2
]))

# 5. Named nimcall procs in invariant seq/array of closures MUST STILL FAIL (preserves t2614)
proc namedAdd(x: int): int {.gcsafe.} = x + 1
doAssert not compiles(Holder(list: @[namedAdd]))

echo "closure ctor inference passed"
