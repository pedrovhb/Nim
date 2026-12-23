# Portable Spans and Index Arenas

## When to Reach for This

Reach for this pattern when implementing trees, graphs, tokenizers, parsers, or
IRs that need parent/sibling/cyclic links or zero-copy slice views across
**C (`--mm:arc`, `--mm:orc`), Nim VM (`const`), and `nim js`**—without `ref
object` cycle leaks, raw `ptr`/`UncheckedArray` unsafety, or `O(N^2)` substring
copies.

## The Naive Trap

Three common shortcuts break portability, memory safety, or type discipline:

1. **`ref object` back-edges leak under `--mm:arc`; `ptr` fails on VM and JS.**
   Parent/sibling `ref` cycles silently leak under `--mm:arc` unless every
   back-edge is manually cleared, while `ptr Node` or `UncheckedArray` cannot
   evaluate in `const` VM or compile to JS.
2. **Raw `int` handles invite cross-table mix-ups and `0`-default bugs.**
   Plain `int` indices (with `-1` for none) let callers index `edges[nodeIdx]`
   silently, and a zero-initialized struct field points to slot `0` instead of
   "unset".
3. **`toOpenArray` uses inclusive upper bounds—trapping on empty spans.**
   In Nim, `toOpenArray(buf, lo, hi)` treats `hi` as **inclusive**. Passing
   `(off, off)` yields 1 element, passing `(off, off + len)` reads 1 element
   past the end, and naive bounds logic crashes on `len == 0` unless empty spans
   map specifically to `(off, off - 1)`:

   ```nim
   # trap_inclusive_openarray.nim
   proc badCount(s: string; off, length: int): int =
     for _ in toOpenArray(s, off, off + length): # Defect / reads length + 1!
       inc result
   ```

## The Pattern

Represent handles as **1-based `distinct uint32` IDs** (so `0` is automatically
`Invalid` on default initialization, handles cannot mix across tables, and all
IDs are identically 32-bit across C, VM, and JS), represent slices as compact
**`(off, len)` `uint32` spans** into a single backing buffer, and convert spans
through one `spanBounds` helper supporting `toOpenArray`:

```nim
# arena_spans.nim
type
  NodeId* = distinct uint32
  Span* = object
    off*: uint32
    len*: uint32

  TreeNode* = object
    label: Span
    parent*: NodeId
    firstChild*: NodeId
    nextSibling*: NodeId

  TextTree* = object
    buf: string
    nodes: seq[TreeNode]

func `==`*(a, b: NodeId): bool {.borrow.}
func isValid*(id: NodeId): bool {.inline, raises: [].} = uint32(id) != 0'u32
func idx(id: NodeId): int {.inline, raises: [].} = int(uint32(id)) - 1

func addSpan*(t: var TextTree; s: string): Span {.raises: [].} =
  doAssert uint64(t.buf.len) <= uint64(high(uint32)) and uint64(s.len) <= uint64(high(uint32)) - uint64(t.buf.len)
  let off = uint32(t.buf.len)
  t.buf.add(s)
  Span(off: off, len: uint32(s.len))

func spanBounds*(bufLen: int; sp: Span): (int, int) {.inline.} =
  ## Maps (off, len) to inclusive (lo, hi) bounds for `toOpenArray`,
  ## representing empty spans cleanly as (off, off - 1) for any off in 0..bufLen.
  let lo = int(sp.off)
  doAssert lo <= bufLen and int(sp.len) <= bufLen - lo
  (lo, lo + int(sp.len) - 1)

func nodeSpan*(t: TextTree; id: NodeId): Span {.inline.} =
  doAssert id.isValid
  t.nodes[id.idx].label

func mapView*[R](t: TextTree; id: NodeId;
                 fn: proc (xs: openArray[char]): R {.noSideEffect.}): R {.inline.} =
  ## Passes a zero-copy `openArray[char]` slice into `fn` while keeping `t.buf`
  ## private (Nim forbids `openArray` return types and `let` bindings).
  let (lo, hi) = spanBounds(t.buf.len, t.nodeSpan(id))
  fn(toOpenArray(t.buf, lo, hi))

func spanText*(t: TextTree; sp: Span): string {.raises: [].} =
  let (lo, hi) = spanBounds(t.buf.len, sp)
  if hi < lo: return ""
  result = newString(hi - lo + 1)
  for i in 0 .. (hi - lo):
    result[i] = t.buf[lo + i]

func labelText*(t: TextTree; id: NodeId): string {.inline.} =
  doAssert id.isValid
  t.spanText(t.nodes[id.idx].label)

func addNode*(t: var TextTree; label: string; parent = NodeId(0)): NodeId {.raises: [].} =
  let sp = t.addSpan(label)
  t.nodes.add(TreeNode(label: sp, parent: parent))
  result = NodeId(uint32(t.nodes.len))
  if parent.isValid:
    let p = parent.idx
    t.nodes[result.idx].nextSibling = t.nodes[p].firstChild # prepends child
    t.nodes[p].firstChild = result

func parentOf*(t: TextTree; id: NodeId): NodeId {.inline.} =
  doAssert id.isValid
  t.nodes[id.idx].parent

func firstChildOf*(t: TextTree; id: NodeId): NodeId {.inline.} =
  doAssert id.isValid
  t.nodes[id.idx].firstChild

func nextSiblingOf*(t: TextTree; id: NodeId): NodeId {.inline.} =
  doAssert id.isValid
  t.nodes[id.idx].nextSibling
```

Parent-linked trees and zero-copy `openArray` views—including empty spans at
both `off == 0` and `off == buf.len`—execute identically across Nim VM `const`,
C (`--mm:arc`, `--mm:orc`, `-d:release`), and `nim js`:

```nim
# arena_main.nim
import arena_spans

proc countChars(xs: openArray[char]): int = xs.len

proc run(): string =
  var t = TextTree()
  let root = t.addNode("root")
  let emptyMid = t.addNode("", root)   # empty span at off = 4
  let leaf = t.addNode("leaf", root)
  let emptyEnd = t.addNode("", root)   # empty span at off = 8 (buf.len)
  doAssert t.parentOf(leaf) == root
  doAssert t.mapView(emptyMid, countChars) == 0
  doAssert t.mapView(leaf, countChars) == 4
  doAssert t.mapView(emptyEnd, countChars) == 0
  var cur = t.firstChildOf(root)
  while cur.isValid:
    if result.len > 0: result.add(",")
    result.add("[" & t.labelText(cur) & "]")
    cur = t.nextSiblingOf(cur)

const vmOut = run()
let rtOut = run()
doAssert vmOut == rtOut
doAssert rtOut == "[],[leaf],[]"
```

## Why It Works & Key Invariants

- **Zero-init means unset.** Because `1`-based `NodeId` reserves `0'u32` as
  `Invalid`, default-initialized `TreeNode` fields start invalid with no
  `{.requiresInit.}` friction and without confusing "unset" with index `0`.
- **No reference cycles, ever.** Parent, child, and sibling links are plain
  `uint32` values inside flat `seq` buffers, so tearing down `TextTree` frees
  one string and one seq cleanly under `--mm:arc` with zero cycle collector
  overhead.
- **Identical 32-bit representation on C, VM, and JS.** Using `uint32` for IDs
  and span offsets avoids 32-bit JS `int` vs. 64-bit C/VM `int` mismatch
  (see [Cross-Target Verification](cross-target-verification.md)) and packs two
  fields into 8 bytes.
- **Empty-span invariant for `toOpenArray`.** `toOpenArray(buf, lo, hi)`
  requires `0 <= lo <= buf.len` and `hi == lo - 1` for length `0` (so `lo == 0,
  hi == -1` and `lo == buf.len, hi == buf.len - 1` are both valid empty slices).
  Validating `lo <= bufLen and len <= bufLen - lo` once in `spanBounds` keeps
  overflows and negative ranges impossible.

## Pitfalls & When Not to Use It

- **Never keep raw `openArray` views across arena mutations.** Adding to
  `t.buf` can reallocate the backing `string`/`seq`, invalidating any borrowed
  `openArray` view; store `Span` and `NodeId` handles, and materialize `mapView(...)`
  only at read sites.
- **Deleting individual nodes leaves tombstones unless generation-tagged.**
  Append-only arenas never dangle; if you reuse freed slots, add a `gen: uint32`
  epoch field inside `(idx, gen)` so stale handles fail validation instead of
  aliasing newly allocated nodes.
- **Beware capacity overflow above 4 GiB.** `uint32` spans assume total arena
  bytes and node counts stay below `2^32 - 1`.
- **When not to use it:** For a small, ephemeral tree with no back-edges or
  cycles where `--mm:orc` or simple `seq[Child]` value trees already suffice,
  plain recursive value `object`s are simpler.
