# `ensureMove(local)` rejected on closure-iterator locals lifted into `:envP`

## Status

Documented compiler boundary (intentional rejection; not patched via a naive
`isAnalysableFieldAccess` override because doing so without a state-machine-aware
DFA is provably unsound).

## Symptom

Inside a `{.closure.}` iterator (including `{.task.}` routines lowered to
closure iterators), applying `ensureMove(local)` to a local variable lifted
into the closure environment fails at compile time:

- For copyable types (`string`, `seq`, plain `object`):
  - Assignment RHS (`var r = ensureMove(s)`):
    ```
    Error: cannot move ':envP.s', which introduces an implicit copy
    ```
  - `sink` argument (`consume(ensureMove(s))`):
    ```
    Error: cannot move ':envP.s', passing ':envP.s' to a sink parameter introduces an implicit copy
    ```
- For affine types (`=copy {.error.}`):
  ```
  Error: '=dup' is not available for type <Affine>, which is inferred from unavailable '=copy'; requires a copy because ':envP.a' is captured by a closure environment and cannot be moved
  ```
- Notably, this also happens when a local is declared *after* a `yield` and
  consumed *before* the next `yield`, if its lexical scope remains open across
  that subsequent `yield`.

Minimal reproducers:

```nim
proc consume(s: sink string): string = s

iterator itCopy(): string {.closure.} =
  var s = "hello"
  yield "step1"
  let r = consume(ensureMove(s))  # Error: cannot move ':envP.s', ...
  yield r
```

```nim
type Affine = object
  data: string
proc `=copy`(dst: var Affine; src: Affine) {.error: "no copy".}
proc consume(a: sink Affine): string = a.data

iterator itScopedAcrossYield(): string {.closure.} =
  yield "before"
  var a = Affine(data: "hello")
  let r = consume(ensureMove(a))  # Still lifted to `:envP.a` because `yield r` is in `a`'s scope!
  yield r
```

## Root Cause & Why a Local Patch Is Unsound

Three compiler passes interact here:

1. **Closure-iterator environment lifting (`compiler/closureiters.nim`):**
   `transformClosureIterator` runs inside `transformBody` *before*
   `injectDestructorCalls`. It lifts a local into a field of `:envP` (a `ref`
   closure environment object) whenever either:
   - `extendLifetimes` (`closureiters.nim:1497-1555`) sees a local with
     `hasDestructor(s.typ)` or `containsGarbageCollectedRef(s.typ)` still in
     lexical scope at any `yield` (required to preserve ARC/ORC scope-based
     destruction instead of destroying at `yield`, bug #26041), or
   - `detectCapturedVars` (`closureiters.nim:1560-1587`) sees the local
     referenced in more than one state.

   `transformStateAssignments` and `wrapIntoStateLoop`
   (`closureiters.nim:1206-1360`) then lower the body into:
   ```nim
   while true:
     block :stateLoop:
       try: # when yields occur inside try/finally
         case :envP[].:state
         of 0:
           ...
           :envP[].:state = 1
           return                 # yield!
         of 1:
           ...
           :envP[].:state = 2
           break :stateLoop
         ...
       except:
         :envP[].:state = exceptionTable[:envP[].:state]
         ...
   ```

2. **`isAnalysableFieldAccess` rejects `:envP` (`compiler/aliasanalysis.nim:23-44`):**
   Dereferences through non-`tyOwned` `tyRef` parameters return `false`. Because
   `:envP` is a `tyRef` closure environment parameter, `injectdestructors.nim`
   refuses last-read sinking on `:envP[].local`, falls back to copying, and
   `c.inEnsureMove > 0` reports the move failure.

3. **`dfa.nim` cannot soundly analyze the lowered state machine:**
   Merely allowing `:envP[].field` in `isAnalysableFieldAccess` would be
   **unsound** for four independent reasons:
   - **Silent use-after-move across `yield` (false negative):** `dfa.nim`
     treats `nkReturnStmt` (`:envP[].:state = K; return`) as exiting the
     routine (`genBreakOrRaiseAux(c, 0, n)`) and does *not* connect it to
     `of K:`. For `consume(ensureMove(x)); yield; echo x` (and even plain
     `consume(x); yield; echo x` without `ensureMove`!), `isLastReadImpl` would
     never visit the post-`yield` state and would silently move and zero
     `:envP[].x` while still live!
   - **False loop back-edges (false positive):** `dfa.nim` models the outer
     `while true: case :envP[].:state:` as jumping from every non-`yield` state
     back to the `case` header and forking into *all* states (including the
     current state), so `isLastReadImpl` would reject single-use locals in
     non-yielding states anyway.
   - **Dynamic state transitions & inner-closure aliasing:** `try`/`finally`
     across `yield` dispatches through runtime `:envP[].:finallyPathN` slots
     and `exceptionTable[:envP[].:state]`; furthermore, nested closures inside
     the iterator capture `:envP` via `:up` and can read or mutate
     `:envP[].local` during opaque calls or across `yield` without mentioning
     `:envP` at the call site.
   - **Linear types (`=destroy {.error.}`) cannot reside in `:envP`:** Because
     a suspended closure iterator can be dropped/cancelled before completion,
     `:envP`'s synthesized `=destroy` must destroy all lifted fields, so
     rejecting linear types lifted across a `yield` is sound and necessary.

Soundly supporting `ensureMove` on lifted `:envP` fields would require both a
state-machine-aware CFG in `compiler/dfa.nim` (modeling exact yield resumption,
`exceptionTable`, and `:finallyPath` edges instead of `while true: case`) and
field-level non-escape tracking separating iterator-private fields from
`addr`-taken or inner-closure-captured fields.

## Idiomatic Workarounds

1. **Scope non-suspended locals in a `block:` with no `yield` (preferred when
   the value does not need to survive a `yield`):**
   Ending the local's lexical scope before the next `yield` prevents
   `extendLifetimes` from lifting it into `:envP`. The local stays on the stack,
   so `ensureMove(local)`—and even linear (`=destroy {.error.}`) values—work
   natively:

   ```nim
   iterator itInBlock(): string {.closure.} =
     yield "before"
     var r: string
     block:
       var a = Affine(data: "hello")
       r = consume(ensureMove(a))  # OK: `a` is stack-local, not in `:envP`
     yield r
   ```

2. **Use explicit `move(local)` for copyable or affine (`=copy {.error.}`)
   locals that must live across a `yield`:**
   `move(local)` lowers directly to a shallow move plus `wasMoved(:envP[].local)`
   (zeroing the environment slot via `nimZeroMem`), performing zero copies,
   zero leaks, and safe destruction if the iterator later exits or is
   abandoned. Note that unlike `ensureMove`, `move` does *not* statically reject
   subsequent reads of the zeroed slot—treat `move(local)` as an explicit
   ownership transfer.

   ```nim
   iterator itWithMove(): string {.closure.} =
     var a = Affine(data: "hello")
     yield "before"
     let r = consume(move(a))  # OK: moves `:envP.a` and zeroes it via `wasMoved`
     yield r
   ```

## Validation

Verified empirically on `pedro/devel` (`0970211` + `pipelines.nim` fix) with
`--mm:arc` and `--mm:orc`:
- `ensureMove` on lifted `:envP.s` / `:envP.a` produces the exact diagnostics
  above.
- `block:` scoping before `yield` compiles and runs cleanly for both affine
  (`=copy {.error.}`) and linear (`=destroy {.error.}`) locals with
  `ensureMove`.
- `move(a)` on lifted `:envP.a` compiles and runs cleanly for affine locals and
  emits `nimZeroMem(&(*colonenvP__1).a_1, ...)` in C with no copy hook called.
