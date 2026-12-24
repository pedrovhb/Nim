# RFC W-6: First-Class `--os:wasip2` and `--os:wasm_browser` WebAssembly Target Presets

## Motivation

Prior `nimjax` WebAssembly builds (`examples/wgpu_host_guest/build.sh` and `examples/build_lewm_wasm.sh`) had to bypass Nim's driver with `--compileOnly --os:any --cpu:wasm32 --exceptions:goto -d:noSignalHandler -d:useMalloc`, hand-rolled C freestanding shims (`malloc`/`calloc`/`realloc`/`free`/`memcpy`/`abort`/`exit`), explicit `wasi-sdk` clang/linker invocations, and `-Wno-incompatible-pointer-types` workarounds.

Building on `pedrovhb/Nim`'s native `--os:wasi` foundation (`bf22589ce`, `dbbbe83f6`, `37a898f73`), this change promotes two ergonomic, zero-boilerplate presets to first-class `--os:` targets:

1. **`--os:wasip2`** — canonical WASI Preview 2 Component target preset.
2. **`--os:wasm_browser`** (canonical OS name `WasmBrowser`; CLI alias `--os:wasmbrowser` supported via `cmpIgnoreStyle`) — standalone, zero-import browser WebAssembly target.

## Preset Matrix

| Feature | `--os:wasip2` | `--os:wasm_browser` / `--os:wasmbrowser` |
| :--- | :--- | :--- |
| `TSystemOS` | `osWasi` (`nameToOS("wasip2") == osWasi`) | `osWasmBrowser` (`OS[osWasmBrowser].name = "WasmBrowser"`) |
| Default CPU | `wasm32` (preserves `--cpu:wasm64` in either flag order) | `wasm32` (preserves `--cpu:wasm64` in either flag order) |
| Defined symbols | `wasip2`, `wasi`, `wasm`, `wasm32`/`wasm64`, `posix`, `unix`, `noSignalHandler` | `wasm_browser`, `wasmbrowser`, `wasm`, `wasm32`/`wasm64`, `noSignalHandler`, `useMalloc` (NOT `posix`/`wasi`) |
| C compiler & triple | `WASI_SDK_PATH/bin/clang --target=wasm32-wasip2 --sysroot=$WASI_SDK_PATH/share/wasi-sysroot` | `WASI_SDK_PATH/bin/clang --target=wasm32-wasip1 --sysroot=$WASI_SDK_PATH/share/wasi-sysroot` (or `wasm32-unknown-unknown` without sysroot; overridable via `-d:wasmBrowserTarget:<triple>`) |
| Link flags | WASI P2 Component via `wasm-component-ld` (`wasi:cli/run` command or `-mexec-model=reactor` with `--noMain:on` / `-d:wasiReactor`) | `-nostdlib -Wl,--no-entry -Wl,--gc-sections -Wl,--export-dynamic -Wl,--export-memory -Wl,--allow-multiple-definition` + pure-compute `libc.a` & `libclang_rt.builtins.a` |
| Allocator | `osalloc.nim` `c_malloc`-backed page allocator (or `-d:useMalloc`) | Built-in zero-import growable linear-memory free-list allocator (`__builtin_wasm_memory_grow`) in `lib/system/ansi_c.nim` |
| Signal / stderr / quit | `noSignalHandler` + `wasi` guards (no `<signal.h>` or `posix_spawnp`) | `noSignalHandler` + `wasm_browser` guards; `rawWrite`/`writeToStdErr`/`echoBinSafe` are no-ops; `c_abort`/`rawQuit` lower to `__builtin_trap` |
| Entrypoint | `main()` (command) or idempotent `NimMain` + constructor (reactor) | `noMain:on`, `exceptions:goto`, idempotent exported `NimMain`, all `{.exportc, dynlib.}` procs automatically exported |
| Host imports | Standard WASI Preview 2 (`0.2.x`) component imports | **0 imports** (directly instantiable with `WebAssembly.instantiate(bytes, {})` or `wasmtime --invoke`) |

## Key Implementation Details

- **`compiler/platform.nim`**: Added `osWasmBrowser` (`exeExt: ".wasm"`, `props: {}`) and mapped `wasip2` -> `osWasi` in `nameToOS`.
- **`compiler/commands.nim`**: Handled `--os:wasip2` (defaults CPU to `wasm32` if not already `wasm32`/`wasm64`, defines `wasip2` and `noSignalHandler`, clears `wasiPreview1`/`wasiPreview3`) and `--os:wasm_browser` / `--os:wasmbrowser` (defaults CPU to `wasm32`, defines `noSignalHandler` and `useMalloc`).
- **`compiler/options.nim`**: Exposed `defined(wasip2)` for WASI Preview 2 builds (`osWasi` without `wasiPreview1`/`wasiPreview3`).
- **`compiler/extccomp.nim`**:
  - Unified `wasiSysrootPath` so `--sysroot=$WASI_SDK_PATH/share/wasi-sysroot` is passed explicitly whenever present (in addition to `WASI_SYSROOT`), eliminating reliance on implicit clang sysroot probing.
  - Added `wasmBrowserTargetTriple` and `wasmBrowserRuntimeLibs` to link pure-compute math (`libc.a`) and compiler builtins (`libclang_rt.builtins.a`) with `-nostdlib -Wl,--no-entry -Wl,--gc-sections -Wl,--export-dynamic -Wl,--export-memory` and optional `-d:wasmStackSize:<bytes>`.
- **`compiler/cgen.nim`**: Emits idempotent `N_LIB_EXPORT` `NimMain()` (guarded by `nimMainInitialized`) without `main()` for `osWasmBrowser`.
- **`config/nim.cfg`**: Added `@if wasm_browser:` preset (`cpu = wasm32`, `cc = clang`, `threads:off`, `noMain:on`, `exceptions:goto`, `define:noSignalHandler`, `define:useMalloc`, `-fno-exceptions -ffunction-sections -fdata-sections`).
- **`lib/system/`** (`ansi_c.nim`, `excpt.nim`, `rawquits.nim`, `dyncalls.nim`, `osalloc.nim`, `platforms.nim`, `system.nim`, `std/syncio.nim`): Added zero-import `wasm_browser` runtime hooks including a 16-byte-aligned growable linear-memory free-list allocator backed by `__builtin_wasm_memory_grow`, enabling `--mm:arc`/`--mm:orc`, `seq`, `string`, and `std/math` with zero WASI imports and zero `-Wno-incompatible-pointer-types` flags.

## Live Verification (`wasi-sdk-35.0`, `wasm-tools` 1.264.0, `wasmtime` 52.0.1)

All live builds compiled cleanly with `--passC:-Werror=incompatible-pointer-types` (zero pointer-type warnings or errors):
- `--os:wasip2 --mm:arc -d:release`: validated with `wasm-tools validate --features all`, emitted WASI P2 `0.2.12` component (`wasi:cli/run`), executed live in `wasmtime`.
- `--os:wasm_browser --mm:arc -d:release`: validated with `wasm-tools validate`, verified **0 imports** via `wasm-tools print`, invoked exported math + 640 KiB heap-stress functions live via `wasmtime --invoke`.
- `nimjax` `examples/wgpu_host_guest/main.nim` compiled directly with `--os:wasip2 --mm:arc -d:release --passC:-Werror=incompatible-pointer-types`, validated with `wasm-tools validate --features all`, and executed live in `wasmtime`.
- `nimjax` `examples/lewm_pusht_wasm.nim` compiled in a single command with `--os:wasm_browser --mm:arc -d:release -d:lewmWasmInferenceOnly --checks:off --passC:-Werror=incompatible-pointer-types`, validated with `wasm-tools validate`, verified **0 imports**, and executed live via `wasmtime --invoke pusht_plan_and_step 2`.
- Regression tests: `tests/compilerapi/twasi_target.nim`, `tests/compilerapi/twasi_stdlib.nim`, `tests/wasm/twasi_p2_target.nim`, and `tests/wasm/twasm_browser_target.nim`.
