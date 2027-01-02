# pedrovhb/Nim (`pedro/devel`)

Maintained Nim 2.4.x fork ([`pedrovhb/Nim`](https://github.com/pedrovhb/Nim), branch `pedro/devel`) tracking upstream `nim-lang/Nim` with compiler fixes, linear/affine ownership hardening, declaration concept contracts, embedded VM/WASI support, and bundled FTLC compilation for fast agent iteration.

## Start Here

| Need | Read |
| --- | --- |
| Fork history, local compiler builds (`mise run build`), upstream sync | [`FORK.md`](FORK.md) |
| Checkout rules, commit discipline, delegation workflow | [`AGENTS.md`](AGENTS.md) |
| Evergreen Nim library & API design patterns (linear types, `typeBoundOps`, vtables, cross-target tests) | [`doc/patterns/README.md`](doc/patterns/README.md) |
| Maintained compiler defect notes and boundary records | [`pedro_notes/defects/README.md`](pedro_notes/defects/README.md) |
| Linux tarball install, checksums, and VM embedding | [`tools/pedro_release/README.md`](tools/pedro_release/README.md) |

## What Makes This Fork Distinct

- **Modulo-`Defect` linear & affine types:** Explicit discharge checking for `=destroy {.error.}` across normal exits, composites, `case` objects, exception-guarded `sink` argument staging, and exhaustive `nkVarTuple` linear tuple destructuring (`var (a, b) = ...`); inactive-branch `{.requiresInit.}` skipping for generic `Result[LinearT, E]` / `Option[LinearT]` wrappers; and `nim check` destructor analysis on all concrete project routines (called or uncalled). See [`doc/patterns/modulo-defect-linear-types.md`](doc/patterns/modulo-defect-linear-types.md) and [`doc/patterns/linear-typestate-and-composition.md`](doc/patterns/linear-typestate-and-composition.md).
- **Declaration `concept` contracts & diagnostics:** Enforces directional modes (`var`/`sink`/`lent Self`), effect/purity contracts, `of A, B` concept inheritance, and reports the specific unsatisfied requirement (plus candidate mismatch reasons) on type mismatch instead of a bare `type mismatch`.
- **Open dispatch & structural matching:** Verified `typeBoundOps` open dispatch and cross-target closure vtable erasure ([`doc/patterns/`](doc/patterns/README.md)), plus native sum types paired with [`pedrovhb/nmatch`](https://github.com/pedrovhb/nmatch) for exhaustive structural pattern matching—including consuming linear native sum types without modifying compiler `case` lowering.
- **Embedded VM & WASI:** Static `libffi` VM embedding (`-d:nimcore -d:nimHasLibFFI`), WASI command/reactor builds (`--os:wasi`, `-d:wasiReactor`), and optional process-free VM builds (`-d:nimNoVmProcesses`).
- **First-class FTLC backend (`--cc:ftlc`):** Single-shot whole-program C/WASI compilation with bundled `bin/ftlc` in Linux release archives.

## Default C/WASI Compiler: FTLC (`--cc:ftlc`)

[FTLC](https://github.com/rysana-os/ftlc) is a fast, self-contained static C/WASI compiler. **Use `--cc:ftlc` as the default C backend for agent development, prototyping, and test iteration unless you have a concrete reason to use `gcc` or `clang`.**

Head-to-head benchmarks on Linux x86-64 ([`pedro_notes/ftlc_backend_benchmarks.md`](pedro_notes/ftlc_backend_benchmarks.md)):
- **Native `-d:release` compile+link:** **8.0x–49.7x faster** than GCC 12.2 and **8.7x–30.6x faster** than Clang 14; cold full release builds run **1.81x–3.98x faster** (228-TU `compiler/nim.nim`: 25.99 s FTLC vs. 103.51 s GCC / 28.69 s vs. 113.70 s Clang).
- **Warm 1-line edits on large projects:** Add `-d:ftlcCache` to cut warm rebuild wall time on `compiler/nim.nim` by **19% (debug)** to **33% (release)**.
- **Runtime speed:** Release compute kernels run within **1.16x** of GCC `-O3` (`102.0 ms` vs. `88.3 ms`).
- **WASI (`wasm32`/`wasm64`):** Backend compile+link is **7.3x–15.7x faster** than Clang 23 / WASI SDK 35 with automatic `{.exportc, dynlib.}` and `NimMain` reactor exports.

**When to switch to `--cc:gcc` or `--cc:clang`:**
- Shipping long-lived release binaries where peak throughput matters (`bin/nim` built with GCC/Clang `-O3` runs **15%–38% faster** than FTLC `-O3`).
- Peak production Wasm compute (Clang WASI runs ~1.35x faster under Wasmtime).
- **Prebuilt native libraries (`-l<lib>` / `{.passL: "-l...".}`):** FTLC builds a program and its dependencies from source and rejects `-l<prebuilt_lib>` flags (e.g. `ftlc: error: -lcares: FTLC does not link prebuilt libraries ...`). Use `--cc:gcc` or `--cc:clang` when a module links prebuilt libraries via `{.passL: "-l<lib>".}` (runtime `dynlib:` loading still works with `--cc:ftlc`).
- Shared libraries (`.so` / `dlopen`), zero-import `--os:wasm_browser`, `nim cpp --threads:on`, full Linux DNS resolution, linking external static archives like the `libffi` VM host, or platforms without a bundled `ftlc` binary.

## Prebuilt Binaries (`nim` + `ftlc`)

- **Linux x86-64 & ARM64 (`glibc >= 2.31`):** Download `nim-linux-x64.tar.xz` or `nim-linux-arm64.tar.xz` (+ `SHA256SUMS`) from [`pedro-nightly`](https://github.com/pedrovhb/Nim/releases/tag/pedro-nightly) or an immutable commit release `pedro-<full commit SHA>` in [`pedrovhb/Nim/releases`](https://github.com/pedrovhb/Nim/releases). Unpacking places both `bin/nim` and `bin/ftlc` directly on `PATH`, alongside `nimble`, `testament`, matching `compiler/` + `lib/`, and static `libffi`.
- **Standalone FTLC binaries** (including macOS ARM64, Windows x64, CUDA, and `ftlc-wasm32-wasi.wasm` / `ftlc-wasm64-wasi.wasm`): [`rysana-os/ftlc/releases`](https://github.com/rysana-os/ftlc/releases).

```sh
sha256sum --ignore-missing -c SHA256SUMS
tar -xJf nim-linux-x64.tar.xz
export PATH="$PWD/nim-linux-x64/bin:$PATH"
nim --version && ftlc --version
```

## Fast Iteration vs. Lockdown Verification

Optimize for wall-clock velocity during active editing, then run the full matrix before committing:

```sh
# 1. Fast inner loop (semantic + destructor checks across all concrete project procs, plus rapid native runs)
nim check src/my_module.nim
nim r --cc:ftlc tests/t_unit.nim
nim c --cc:ftlc -d:release -r tests/t_unit.nim
nim c --cc:ftlc -d:ftlcCache compiler/nim.nim    # large 200+ TU rebuilds

# 2. Lockdown verification before finalizing / committing (see doc/patterns/cross-target-verification.md)
nim c  -r --mm:arc --warningAsError:UnusedImport --warningAsError:UnreachableCode tests/t_oracle.nim
nim c  -r --mm:orc --warningAsError:UnusedImport --warningAsError:UnreachableCode tests/t_oracle.nim
nim c  -r --mm:arc -d:release tests/t_oracle.nim
nim js -r tests/t_oracle.nim

# 3. Local compiler changes (2-stage release build -> bin/nim-local + Testament)
mise run build tests/destructor/tlinear_discharge.nim concepts
```

> **Negative linear tests & DCE:** `nim check` checks every concrete routine in project modules (called or uncalled), whereas `nim c` (including `--app:lib`) and `nim js` only run destructor injection on routines reachable from top-level code or marked `{.exportc.}`/`{.dynlib.}`. Negative fixtures tested under `nim c`/`nim js` must invoke the leaking proc (or export it to C).

## Repository Map & License

- `compiler/` — Nim compiler sources (`sem*`, `concepts`, `injectdestructors`, `optimizer`, `extccomp`, `vm*`).
- `lib/` — Standard library (`system/`, `pure/`, `std/`, `impure/`, `wrappers/`).
- `config/` — Compiler defaults (`nim.cfg` includes `--cc:ftlc` configuration).
- `doc/patterns/` — Fork architectural patterns; `doc/` — upstream manuals.
- `tests/` — Testament regression suite (`testament pat ...` / `testament cat ...`).
- `tools/pedro_release/` & `.github/workflows/pedro_release.yml` — Linux x64/arm64 toolchain & `bin/ftlc` packaging.
- `pedro_notes/` — Defect notes, benchmarks, and validation receipts.

Licensed under the MIT License ([`copying.txt`](copying.txt)). Copyright © 2006-2026 Andreas Rumpf and Nim contributors.
