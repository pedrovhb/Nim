# Browser embedding continuation — 16 November 2026

This continuation starts from maintained compiler head `557100b14`, preserving
the nested-iterator and indirect-closure fixes already present. No upstream merge
or new checkout was created. The implementation remains in `/bprojs/nim_repo` on
`pedro/devel`; the browser and retained-session adapter are in
`/bprojs/nim_vm_lab`.

## Independent implementation commits

| Commit | Change | Regression |
| --- | --- | --- |
| `b7812be76` | Release the owned VM expression result after materializing a host value | `tvmexpressionresult.nim` |
| `af32b5c21` | Pair NimScript defines with the existing complete callback installer | `tinterpreterospaths.nim` |
| `e69c296b2` | Expose retained-context semantic expression checking and complete VM expression entry behavior | `tinterpreterexpressions.nim` |
| `ce04444a4` | Add the opt-out `nimNoVmProcesses` build capability | `tnimeval_processes.nim` |
| `9d28346b0` | Supply compiler source storage through an optional host provider | `tsourceprovider.nim` |

Each commit contains its own implementation, focused test and defect/feature
note. All regressions are under `tests/compilerapi/`. Index updates and these
receipts are separate bookkeeping, not bundled compiler behavior changes.

## Executed native validation

| Area | Result and evidence |
| --- | --- |
| Expression result ownership | Baseline retained 196,688 VM payload bytes after the first repeated pair; repaired ORC and refc runs pass. See `logs/expr-result-*.log` |
| Complete NimScript setup | Baseline `std/os` import fails at `cmpic`; repaired facade test passes real path/cwd/environment operations. See `logs/os-*.log` |
| NimScript and ordinary controls | Real command-line NimScript, a macOS-target conditional-path control on Linux, and ordinary compiled source pass. These do not claim execution on macOS hardware. See `logs/nims-*-final.log` and `ordinary-final.log` |
| Compiler expression semantics | ORC and refc pass overloads, generics, defaults, named args, converter, varargs, void, managed values, stable VM payloads/stack/global/symbol counts and fresh budgets. See `logs/semantic-*.log` |
| Process capability | Native enabled and disabled builds both pass actual `staticExec`, `gorgeEx`, `execCmdEx`, full NimScript `exec`, pure operations and check-mode controls. Exact commands/output in `native-controls.json` |
| Source provider | ORC and refc pass the virtual source tree, no-native-fallback, identity, package, dirty-content/hash and diagnostic-line-boundary tests. See `logs/provider-*.log` |
| Native compatibility | Existing `tcompilerapi.nim` output remains unchanged; `nim check -d:nimpretty compiler/msgs.nim` passes. See `native-controls.json` |
| Rebuilt compiler | Installed-compiler provider ORC rerun and both-source-mode Session smoke pass. See `logs/provider-installed.log` and `logs/adapter-both-modes-final-compiler.log` |

The first focused tests used the previously installed ownership-corrected
compiler reporting `42ca97aa4`, compiling the working source under test. The
final installed-compiler checks use source `9d28346b0`. Some logs contain only
compiler/program output; the tests and their matrix directives remain the
canonical reproducible fixtures. The small adapter/path control sources are
preserved alongside the logs, with their original invocation paths recorded.

## Canonical executable

`compiler-build.json` records two release ORC stages: 74.1 and 74.9 seconds in
this run. The source fingerprints were identical before and after both stages.
The installed executable reports:

```text
git hash: 9d28346b085255470124593736a4c83d4d989ebc
sha256: 243cb93e51b7fa349e12a76ac33edec0a583c5e461bbf297003c904195925147
```

The bootstrap is preserved as `bin/nim-before-embedding-repairs`. This is a
verified two-stage self-build, not a complete `koch boot` fixed-point or
cross-platform compiler CI claim.

## Browser integration

The lab replaces the name-plus-JSON Call adapter with source-expression input.
It calls the real compiler semantic operation and VM; no host overload matcher,
per-call wrapper procedure or synthetic result global is introduced. Both
ordinary Nim and complete NimScript are available as source configurations.

The Emscripten build uses `nimNoVmProcesses` and the existing `leanCompiler`
switch. The first full link without `leanCompiler` still retained `posix_spawnp`
through the documentation generator's snippet callback. The existing switch
excludes that unused documentation/JavaScript backend path and native `spawn`
lowering, while preserving the frontend and VM. The final link succeeds without
`useFork`, a missing-symbol shim or relaxed undefined-symbol checking.

Exact browser artifact hashes, build flags, behavioral checks, UI checks and
memory samples are versioned in the lab's `results/wasm/`. Its
`docs/wasm.md` is the current architecture report; the original overload failure
and strict linker-shim alternatives are retained in `results/embedding-repairs/`.

## Boundaries retained

Expression results release their owned VM payload after host materialization,
but emitted bytecode, constants and generic specializations remain in a retained
context. Errors remain terminal in the lab; they do not roll back earlier side
effects. VM storage disposal does not run every interrupted interpreted-local
destructor or execute interpreted global destructor hooks.

`SourceProvider` supplies compiler source storage, not general program OS I/O or
native backend output/cache storage. The native memory-map acceptance fixture is
independent of the browser, which still packages source in Emscripten MEMFS.
The provider snapshot is synchronous and stable per graph; no live-edit
invalidation protocol was added.
