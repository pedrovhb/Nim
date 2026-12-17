# Nim 2.4.5 upstream refresh

Merge `e5862af5d` integrates [34 upstream commits](https://github.com/nim-lang/Nim/compare/e7bc11389...6e44700fb) into `pedro/devel` at `3bd70d8cb`.
Local `devel` tracks `upstream/devel` at `6e44700fb1710a602dfeee6f427b237c58f46947`.

## Conflict resolution

In `compiler/semexprs.nim`, `tryExpr` retains the fork's move-only and destructor checks and performs upstream's generic cache cleanup before restoring the enclosing context.
In `lib/system/excpt.nim`, the fork's VM-aware push and pop operations coexist with upstream's native exception chain cleanup and C++ setjmp handling.

Two follow-up commits have independent regressions.

- `94c6403b1` removes speculative generic procedures from the two new hash indexes and the primary cache.
  A failed inner `compiles` could otherwise satisfy a later invalid call in the enclosing check.
  The [direct cache inspection](../defects/compiles-proc-cache.md) distinguishes retained speculative entries from permanent ones.
- `063ee9765` fixes [VM subscripting through expression concepts](../defects/vm-concept-indexing.md).
  Upstream's precise `[]` overloads address converter selection, while this defect occurs later when the VM selects an operation for the resolved container.

## Linux x86-64 validation

Release ORC builds used the checkout's `lib` and separate compiler executables.
The initial merge candidate `bin/nim-refresh1217-1` was built before the merge commit and reports `3bd70d8cb`.
It passed 28 targeted exception and iterator checks, including `t26583` and `tclosureiterator` with C++ setjmp, and seven VM lab probes.

| Compiler source | Testament category | Passed | Skipped |
| --- | --- | ---: | ---: |
| Cache correction, before indexing correction | `compiles` | 7 | 0 |
| Same | `generics` | 147 | 0 |
| Both corrections | `vm` | 159 | 0 |
| Same | `concepts` | 61 | 1 |
| Same | `overload` | 39 | 0 |
| Same | `closure` | 42 | 1 |

The cache candidate `bin/nim-refresh1217-cache` reports its parent `e5862af5d`.
It rebuilt the compiler as `bin/nim-refresh1217-boot`, which built the indexing candidate `bin/nim-refresh1217-final` from the source of `063ee9765` before that commit, reporting `94c6403b1`.
Testament used the native Node executable on `PATH`.
`tboehmdeepcopy` initially failed to load `libgc.so.1` and passed after adding the installed Boehm GC library directory to `LD_LIBRARY_PATH`.
The skipped cases were `tswizzle` and `texplicit_dummy_closure`.

The final candidate built the runtime lab with `-d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments`.
`NIM_VM_SOURCE` pointed to this checkout and `NIM_VM_STDLIB` to its `lib` directory.
All ten session experiments passed.
The plain session returned `10` for the original `HasSeq[int]` indexing example, resumed a pending future to `42` and recovered from a failed future with `7`.
The lab also ran the new indexing regression as a runtime script.

At `304b536f5`, `nix build --no-link .#default .#nimble` built Nim 2.4.5 and Nimble 0.28.1.
The installed compiler in the Nix store passed `nim e tests/vm/tconceptindexing.nim` and `nim check tests/compiles/tnested_generic_cache.nim` with user configuration disabled.

These checks cover selected suites on Linux x86-64.
They do not establish full-suite or ARM64 results.
