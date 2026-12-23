# Cross-Target Pull Streams

## When to Reach for This

Reach for this pattern when building lazy generators, tokenizers, paginators,
or composable pipelines (`map`, `filter`, `zip`, `take`) that must work
identically across **C (`--mm:arc`, `--mm:orc`, `-d:release`), Nim VM (`const`),
and `nim js`**—with zero per-element heap allocations and deterministic
cleanup on early `break` or return.

## The Naive Trap

Two standard Nim iteration mechanisms hit architectural walls under composition
or cross-target resource control:

1. **Inline `iterator`s cannot be stored, paused, or zipped.** An inline
   `iterator` compiles into a loop body at its single call site: you cannot hold
   two inline iterators side-by-side to `zip(a, b)`, store one in a parser
   struct, or resume one across function calls.
2. **Closure iterators allocate heap environments and awkward termination state.**
   Even where closure iterators run across C, VM (`456e161b5`), and JS, each
   instance heap-allocates a closure environment, calling `it()` manually after
   the last `yield` returns a zero value (`finished(it)` only becomes `true`
   *after* that extra call), and capturing non-copyable (`=copy {.error.}`) state
   inside closure environments is rejected:

   ```nim
   # trap_closure_iter_finish.nim
   iterator gen(): int {.closure.} =
     yield 10

   var it = gen
   let first = it()
   doAssert first == 10
   doAssert not finished(it)  # NOT finished yet after yielding the last item!
   let sentinel = it()        # extra call yields default(int) == 0 before finished(it)
   doAssert sentinel == 0 and finished(it)
   ```

## The Pattern

Model streams as **plain value-state pull cursors** implementing `proc next*(c:
var C; dst: var T): bool`. Build zero-allocation **generic cursor combinators**
(`MapCursor`, `FilterCursor`, `ZipCursor`) over value composition, and expose a
thin inline `iterator items` adapter so callers still get ergonomic `for x in
cur:` syntax:

```nim
# pull_streams.nim
type
  RangeCursor* = object
    cur: int
    stop: int

  FilterCursor*[S, T, Pred] = object
    src: S
    pred: Pred

  MapCursor*[S, T, Fn] = object
    src: S
    fn: Fn

  ZipCursor*[A, B, X, Y] = object
    left: A
    right: B

func initRange*(start, stop: int): RangeCursor {.inline, raises: [].} =
  RangeCursor(cur: start, stop: stop)

proc next*(c: var RangeCursor; dst: var int): bool {.inline, raises: [].} =
  if c.cur < c.stop:
    dst = c.cur
    inc c.cur
    return true
  false

proc filter*[S, T, Pred](src: sink S; _: typedesc[T]; pred: Pred): FilterCursor[S, T, Pred] {.inline.} =
  FilterCursor[S, T, Pred](src: src, pred: pred)

proc next*[S, T, Pred](c: var FilterCursor[S, T, Pred]; dst: var T): bool =
  var item: T
  while c.src.next(item):
    if c.pred(item):
      dst = move(item)
      return true
  false

proc map*[S, T, Fn](src: sink S; _: typedesc[T]; fn: Fn): MapCursor[S, T, Fn] {.inline.} =
  MapCursor[S, T, Fn](src: src, fn: fn)

proc next*[S, T, Fn, U](c: var MapCursor[S, T, Fn]; dst: var U): bool =
  var item: T
  if c.src.next(item):
    dst = c.fn(item)
    return true
  false

proc zip*[A, B, X, Y](a: sink A; _: typedesc[X]; b: sink B; _: typedesc[Y]): ZipCursor[A, B, X, Y] {.inline.} =
  ZipCursor[A, B, X, Y](left: a, right: b)

proc next*[A, B, X, Y](c: var ZipCursor[A, B, X, Y]; dst: var (X, Y)): bool =
  var x: X
  var y: Y
  if c.left.next(x) and c.right.next(y):
    dst = (move(x), move(y))
    return true
  false

iterator items*[S; T](c: var S; _: typedesc[T]): T =
  var v: T
  while c.next(v):
    yield v
```

Pipelines pause, interleave (`zip`), short-circuit cleanly on `break`, and run
identically across Nim VM `const`, C (`--mm:arc`, `--mm:orc`, `-d:release`), and
`nim js` with zero heap allocations:

```nim
# pull_main.nim
import pull_streams

func isEven(x: int): bool {.raises: [].} = (x and 1) == 0
func triple(x: int): int {.raises: [].} = x * 3

proc runPipeline(limit: int): string =
  let evens = initRange(0, 100).filter(int, isEven)
  let scaled = evens.map(int, triple)
  var paired = zip(scaled, int, initRange(10, 20), int)
  var count = 0
  for pair in items(paired, (int, int)):
    if result.len > 0: result.add(";")
    result.add($pair[0] & ":" & $pair[1])
    inc count
    if count >= limit:
      break # early exit tears down value cursors cleanly with zero leaks!

const vmOut = runPipeline(4)
let rtOut = runPipeline(4)
doAssert vmOut == rtOut
doAssert rtOut == "0:10;6:11;12:12;18:13"

# Zero heap growth under ARC/ORC across thousands of iterations.
when not defined(js):
  for _ in 0 ..< 100: discard runPipeline(4)
  when defined(gcOrc): GC_fullCollect()
  let beforeMem = getOccupiedMem()
  for _ in 0 ..< 5000: discard runPipeline(4)
  when defined(gcOrc): GC_fullCollect()
  let afterMem = getOccupiedMem()
  doAssert afterMem <= beforeMem + 4096
```

## Why It Works & Key Invariants

- **`next(c, dst): bool` avoids `Option[T]` wrapping and sentinel confusion.**
  Returning `bool` and writing into `var dst: T` distinguishes end-of-stream
  (`false`) unambiguously from zero values (`0`, `""`) without allocating or
  copying an `Option` wrapper on every step.
- **Value composition gives O(1) stack footprint.** Nesting `FilterCursor` inside
  `MapCursor` inside `ZipCursor` produces one flat stack-allocated value struct
  with zero heap closure allocations (and zero indirect calls if `Pred`/`Fn`
  are stateless functor objects instead of stored proc values).
- **Deterministic early-break cleanup.** Because cursors are regular value
  `object`s (rather than suspended stack frames), breaking out of a `for` loop
  or raising an exception destroys every owned cursor field deterministically
  at scope exit under `--mm:arc` and `--mm:orc`.
- **Clean cross-target parity.** Pure state-machine structs avoid closure
  iterator edge cases while preserving manual step-by-step resumption (`peek`,
  `zip`, parsers) across C, Nim VM `const`, and `nim js`.

## Pitfalls & When Not to Use It

- **Notice Nim's explicit generic parameters on multi-type combinators.** When
  `T` (element type) does not appear directly in `filter(src, pred)`'s parameter
  types, either pass a helper `cursorItemType(S)` or write helper constructors
  that bind `T` from a `typedesc[T]` parameter (`filter(src, int, isEven)`),
  which avoids verbose bracket instantiation at call sites.
- **Pull cursors can own non-copyable state only via `sink`/`move`.** If a
  source cursor owns a buffer or file handle, mark `=copy {.error.}` on the
  source cursor and pass it via `ensureMove` into combinators (`sink S`).
- **Don't pull from `right` in `ZipCursor` if `left` already returned `false`.**
  Always short-circuit `c.left.next(x) and c.right.next(y)` so an exhausted
  left stream never needlessly advances or drops a value from `right`.
- **When not to use it:** If you only need a single-pass loop with no pausing,
  `zip`ping, or struct storage, a plain inline `iterator` is shorter. If you
  genuinely need arbitrary nested coroutine suspension points across complex
  control flow, a closure iterator (`{.closure.}`) may read more cleanly at the
  cost of heap allocation.
