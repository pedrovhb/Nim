# Constructor assignment can read partially overwritten values

## Reproducer and baseline

```nim
var a = [1, 2]
a = [a[1], a[0]]
doAssert a == [2, 1]
```

The first store changes the value that the second element reads.
Two related cases start with the same array.

| Assignment | Expected | Observed before correction |
| --- | --- | --- |
| `a = [a[1], a[0]]` | `[2, 1]` | `[2, 2]` |
| `a = [5, readFirst()]` where the function returns global `a[0]` | `[5, 1]` | `[5, 5]` |
| `a = [7, fail()]` where the second element raises a caught `ValueError` | `[1, 2]` in the handler | `[7, 2]` |

The upstream 2.4.2 executable (`b27dcb4f7`, C with ORC) and the fork's merge candidate (`a0f4ffea7`, upstream `e7bc11389`) reproduced these failures against the refreshed library.
The previous local fork executable (`7ace25d32`) produced the expected values.
The native merge candidate reproduced all three in release builds with C under refc, ARC and ORC, and C++ under ORC.

Upstream [#26728](https://github.com/nim-lang/Nim/pull/26728) had protected assignments against these observations.
[#26946](https://github.com/nim-lang/Nim/pull/26946) removed that protection after a series of large stack allocations.
[#26966](https://github.com/nim-lang/Nim/pull/26966) refined the reverse alias check for object fields.
It left the array stores and the cases involving calls and exceptions exposed.
Applying the inverse of `6e28b6d0a` alone reproduced 16 MiB stack temporaries in the examples from #26923, #26925 and #26926.

## Cause and correction

The native backend can write a constructor into its final location as it evaluates the fields.
For the swap this emitted the equivalent of `a[0] = a[1]` followed by `a[1] = a[0]`.
For a throwing expression, control could leave the constructor after a prefix of the stores.

`compiler/ccgexprs.nim` checks for reads of the destination, including pointer aliases, and for calls or raises that can expose intermediate stores.
For arrays, tuples and objects it evaluates the necessary values into individual temporaries in source order before the first store.
A sequence can use a temporary descriptor.
The enclosing constructor checks the real destination of a nested field.
Checking the inner expression against itself would manufacture an alias and can put a multi-megabyte value on the stack.

An early read can also change if a later field mutates its source, even when the destination is disjoint.
For example, `B(x: p.x, y: bump(p))` must read `p.x` before the increment.
`compiler/aliases.nim` scans siblings backwards to decide which plain reads can wait.
An unknown write prevents deferral, while a write through a typed `var` argument can leave unrelated storage alone.
The destination overlap check remains separate.
This lets a large array stay in place when a different field needs a snapshot.

The [constructor-field cleanup](constructor-field-unwind.md) in `compiler/injectdestructors.nim` uses the same order analysis.
The compiler must register cleanup before native code generation because C temporaries have no Nim scope finalizers.
Even a first assignment can own completed fields when a later one raises.
The fork initializes those owners, arranges for cleanup on unwind, and disarms them after transfer.
Tuple assignment already creates temporaries in `compiler/transf.nim`.
Those owners must survive `longjmp` too, so they are marked volatile for the setjmp exception backend.

## Reproduction and coverage

Use a release compiler built from this fork as described in [FORK.md](../../FORK.md).
From the repository root, with Testament's runtime dependencies on the library search path, run the following.

```sh
bin/nim c -d:release --out:bin/testament testament/testament.nim
bin/testament --nim:bin/nim r tests/ccgbugs/t26712.nim
bin/testament --nim:bin/nim r tests/ccgbugs/tconstructor_read_order.nim
bin/testament --nim:bin/nim r tests/ccgbugs/tconstructor_disjoint_fields.nim
bin/testament --nim:bin/nim r tests/arc/tconstructor_owner_unwind.nim
```

The restored assertions in `t26687`, `t26712`, `t26767`, `t26835`, `t26869` and `tobjconstr_self_alias` come from the parent of the upstream revert.
The additional regressions check reads through indices and escaped pointers, mutation of earlier source fields, disjoint 16 MiB fields with large-stack warnings promoted to errors, and exact destructor counts on failure and success.

On Linux x86-64 the corrected source built in two release stages with ORC.
The stage-two candidate had SHA256 `8f06d88e6aac2f4cf329fa976ad6a25ac39528f53e48c318a131b4ea2e5186df`.
Its embedded revision is the merge parent `a0f4ffea7` because it was built with the correction in the working tree.
All three original observations matched the expected values across the four release configurations above.
Testament passed 691 cases with zero failures across `ccgbugs` (219), `arc` (211), `destructor` (127), `exception` (60), `objects` (48), `tuples` (24) and `alias` (2).
Three POSIX exclusions in `texceptions2` and the disabled `tobjpragma` accounted for four skips.
`nim ic --mm:orc` also passed `t26712` and `tconstructor_read_order`.
Valgrind 3.26.0 reported zero errors and zero bytes in use at exit for `tconstructor_owner_unwind` with ARC, `-d:release` and `-d:useMalloc`.

## Limits

The correction targets native constructor assignments.
It does not change the general return-value optimization rules for `result`, guarantee rollback of side effects performed by user code, or turn every runtime defect into a recoverable exception.
The analysis relies on declared effects and ordinary typed aliasing.
An overlapping large field or one whose value cannot safely be recomputed may still require a large temporary.
The stack tests bound the size of individual generated variables in the tested cases, not the total stack frame.
