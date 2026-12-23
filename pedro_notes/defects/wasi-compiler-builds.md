# Compiler and VM embedding builds fail under `--os:wasi` and `-d:nimNoVmProcesses`

## Symptom

Compiling compiler/VM embedding modules (such as `compiler/nimrepl.nim`) with
`--os:wasi -d:nimNoVmOsOps -d:nimNoVmProcesses -d:nimVmSmallChunks --noMain:on`
hit three independent build failures:

1. `compiler/gorgeimpl.nim(27, 5)` failed Nim compilation under
   `compiler/nim.cfg`'s `--warningAsError:ProveInit` because the
   `when defined(nimNoVmProcesses)` stub called `globalError(...)` without
   initializing `result` (whose return type is `(string, int)`).
2. `compiler/nim.cfg` unconditionally enabled `threads:on`, overriding
   `config/nim.cfg`'s `@if wasi:` `threads:off` default and injecting `-pthread`
   into single-threaded `wasm32-wasip2` clang invocations.
3. `compiler/ic/sharedcounters.nim` unconditionally imported and called
   POSIX `flock(2)` from `<sys/file.h>`, which is undefined in `wasi-libc` and
   unnecessary on single-process Wasm targets, causing `wasm-ld` to fail with
   `undefined symbol: flock` when linking compiler/REPL binaries.

## Change

- `compiler/gorgeimpl.nim`: initialize `result = ("", -1)` before calling
  `globalError(conf, info, vmProcessUnavailable)` in the
  `when defined(nimNoVmProcesses)` branch.
- `compiler/nim.cfg`: guard `threads:on` with `@if not wasi or wasiThreads:`.
- `compiler/ic/sharedcounters.nim`: guard `<sys/file.h>` / `flock(2)` with
  `elif not defined(wasi) and not defined(emscripten):` and make
  `lockExclusive`/`unlock` no-ops on WASI and Emscripten.

## Regression and validation

- `tests/compilerapi/twasi_compiler_build.nim` compiles `compiler/gorgeimpl.nim`
  (with `-d:nimNoVmProcesses`) and `compiler/ic/sharedcounters.nim` under
  `--os:wasi --compileOnly --genScript --noMain:on`, asserting `ProveInit`
  passes, `-pthread` is omitted, and generated C contains no `<sys/file.h>` or
  `flock(`.
- End-to-end verification built `compiler/nimrepl.nim` and a multi-turn
  `ReplSession` driver to `wasm32-wasip2` components, validated them with
  `wasm-tools validate --features all`, and executed multi-turn evaluation,
  stdout capture, and compile-error rollback on `wasmtime`.

## Remaining external boundary

`dist/nimony/src/lib/vfs.nim` (external pinned dependency outside the Nim git
tree) directly imports `getpid` in `osProcessId()`. Linking full compiler/VM
binaries on WASI currently requires `--passL:-lwasi-emulated-getpid` (shipped in
`wasi-sdk`), and running deep recursive semantic analysis inside Wasm requires
increasing the default 64 KiB Wasm C shadow stack (e.g.
`--passL:-Wl,-z,stack-size=4194304`).
