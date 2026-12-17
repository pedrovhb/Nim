# VM indexing through expression concepts

## Reproducer

```nim
type HasSeq[T] = concept x
  x is seq[T]

proc first[T](x: HasSeq[T]): T = x[0]
echo first(@[10, 20])
```

The native C build prints `10`.
`nim e` should print the same value, but rejected `x[0]` with `VM: cannot index a value of type HasSeq[int, HasSeq]`.
Moving the call into a `static` block produced the same error during `nim c`.

## Cause and repair

`sigmatch.typeRel` binds the matched concrete type as the last child of a resolved expression concept.
`semSubscript` checks the index against that concrete type while the parameter retains its concept type.
The C backend's `genBracketExpr` follows both `tyUserTypeClassInst` and `tyUserTypeClass` to select the indexing operation.
The VM's `genIndexLoc` stopped at those wrappers and rejected the container before emitting an instruction.

`genIndexLoc` now skips `tyUserTypeClasses` when selecting the container, preserving the existing `tyTypeDesc` exclusion.
Reads and writes use the existing element offsets, array bounds and string mutation handling.
This change is local to built-in subscripting in the VM.
It leaves concept matching and overload selection unchanged, including the precise `[]` overloads from upstream #26912.

## Validation

On Linux x86-64, [the regression](../../tests/vm/tconceptindexing.nim) failed at `x[0]` on both the upstream 2.4.5 binary at `5b1a7da42` and the fork built from the merge tree `e5862af5d` before the fix.
It checks sequence reads and writes, a nonzero-based array, a heterogeneous tuple and a string matched by a non-generic concept.
The same assertions run at compile time and in the native program.

The release candidate built from `94c6403b1` with the `vmgen` change printed `10` for the reproducer under `nim e` and passed these checks.

```sh
nim=bin/nim-refresh1217-final
"$nim" c -r tests/vm/tconceptindexing.nim
"$nim" e tests/vm/tconceptindexing.nim
"$nim" e tests/concepts/t9289.nim
"$nim" e tests/concepts/tconcept_explicit_generic_param.nim
"$nim" e tests/overload/t26839.nim
```

These checks cover concrete matches of expression concepts.
They do not exercise declaration concepts or custom indexing implementations beyond the existing overload regression.
