# Linear tuple destructuring (`nkVarTuple`)

## Symptom

Unpacking a tuple that contains a linear type (`=destroy {.error.}`) with `let` or `var` fails with `'=destroy' is not available for type <(LinA, LinB)>` even when every unpacked binding is subsequently discharged:

```nim
let (a, b) = makeLinearPair()
consumeA(a)
consumeB(b)
```

## Root Cause

`makeVarTupleSection` in `compiler/semstmts.nim` lowered non-literal tuple unpacking through a hidden `tmpTuple` created with `symkind` (`skLet` or `skVar`) instead of `skTemp`, and skipped `_` slots. Because `injectdestructors.isFullyUnpackedTuple` only elides destruction of tuple temporaries with `sym.kind == skTemp`, the destructor pass still injected `=destroy(tmpTuple)` at scope exit even though every slot was moved out.

Additionally, `compiler/varpartitions.nim` did not link unpacked bindings to their source `skTemp` tuple when inferring cursors, which could mark a managed slot (such as a `string` or `seq` alongside a linear field, or in a plain tuple) as `sfCursor` even when the owning `skTemp` tuple's own destructor was elided.

## Fix

- In `compiler/semstmts.nim` (`makeVarTupleSection`), use `skTemp` for `tmpTuple` on non-`const` tuple unpackings whose bindings do not carry storage/cursor pragmas (`cursor`, `global`, `threadvar`, `compileTime`, `noinit`), and emit explicit `_` bindings instead of skipping `_` so discarded slots are still destroyed (or rejected if linear).
- In `compiler/varpartitions.nim`, record `skTemp` tuple sources in `borrowsFrom` during `cursorInference` and prevent cursor inference on any binding whose source `skTemp` tuple did not become a cursor (`sfCursor`), guaranteeing zero leaks when `isFullyUnpackedTuple` elides destroying the temporary tuple.
- Fixed the `utemp.flagsImpl.incl(sfGenSym)` typo in `compiler/semexprs.nim` (`makeTupleAssignments`).

## Verification

- `tests/destructor/tlinear_tuple_unpack.nim` (`c` and `js`, `--mm:arc` and `--mm:orc`, VM `const` oracle, and runtime `getOccupiedMem()` zero-leak check).
- `tests/destructor/tlinear_tuple_unpack_leaks.nim` (`c --mm:arc`, `c --mm:orc`, `js`, `check`: rejects discarded `_` linear slots, nested discarded linear slots, undischarged bindings, and reuse of an unpacked linear tuple).
- Existing cursor/ARC tuple tests `tests/arc/t19364.nim` and `tests/arc/topt_no_cursor.nim` pass unchanged.
