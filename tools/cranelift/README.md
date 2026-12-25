# Nim Cranelift Backend (`nim clif` / `--backend:cranelift`)

A native x86_64 Linux code generator for Nim backed by [Cranelift](https://cranelift.dev/) (`cranelift-codegen` / `cranelift-object` / `cranelift-jit` 0.139.1).

> **Recommended default for agent development and rapid iteration on Linux x86_64.**
> Use `nim clif` (AOT) or `nim clif --clifMode:jit` (zero-linker JIT) during edit-build-test loops to eliminate GCC backend wait times, then run a final verification pass with `nim c` before shipping or committing production/CI artifacts.

---

## Quickstart

### 1. Build the Cranelift engine once

The Nim compiler itself stays completely Rust-free (`mise run build`, `koch boot`, and release CI workflows do not require Rust). Build the companion `nimclif` binary once from this checkout:

```sh
mise run build-cranelift
```

Or without `mise`:

```sh
cargo build --release --manifest-path tools/cranelift/Cargo.toml
mkdir -p bin
cp tools/cranelift/target/release/nimclif bin/nimclif
cp tools/cranelift/target/release/libnim_cranelift.so bin/libnim_cranelift.so
```

`nim clif` discovers `nimclif` automatically in this order:
1. `--clifBin:<path>`
2. `NIMCLIF_BIN` environment variable
3. Alongside the active `nim` executable (`<nim_dir>/nimclif`)
4. `<prefix>/bin/nimclif`
5. `<prefix>/tools/cranelift/target/{release,debug}/nimclif`
6. `nimclif` on `PATH`

### 2. Compile and run

```sh
# Fast native AOT compile + run (sane defaults: --mm:orc, --exceptions:goto)
nim clif -r app.nim arg1 arg2

# Zero-linker in-memory JIT execution (no final ld step; forwards args directly)
nim clif --clifMode:jit app.nim arg1 arg2

# Compile to $nimcache and run via `nim r`
nim r -b:clif app.nim arg1 arg2

# Fast optimized native build (automatically enables Cranelift --opt)
nim clif -d:release -r app.nim

# Build an ELF64 executable without running
nim clif app.nim
```

---

## Sane Defaults & CLI Options

When invoking `nim clif`, `nim cranelift`, or `--backend:cranelift` / `-b:clif`, the compiler applies these defaults automatically—no boilerplate flags required:

| Setting | Default | Notes |
| --- | --- | --- |
| Memory manager | `--mm:orc` | Supports `orc`, `arc`, `atomicArc`, `none` |
| Exceptions | `--exceptions:goto` | Enforced automatically; incompatible modes fail fast |
| Output mode | `--clifMode:aot` | Produces a standard ELF64 binary (use `--clifMode:jit` to skip linking) |
| Optimization | `none` (debug) / `speed` (`-d:release` or `--opt:speed`) | Automatically passed to `nimclif --opt` |
| IR verifier | `--clifVerify:off` | Turn on (`--clifVerify:on`) when debugging compiler changes |

### Backend flags

- `--clifMode:aot|jit` — Emit native ELF64 `.o` + link (`aot`, default) or compile & execute directly in memory (`jit`, skipping `ld`).
- `--clifVerify:on|off` — Run the Cranelift IR verifier before machine codegen (default: `off`).
- `--clifDump:on|off` — Dump textual CLIF IR to `<nimcache>/<project>.nclf.clif`.
- `--clifBin:PATH` — Override the `nimclif` engine path (also honors `NIMCLIF_BIN`).
- Standard Nim flags `-c` / `--compileOnly` (stops after `.nclf` IR), `--noLinking` (stops after `.clif.o`), `-r` / `--run`, `-o:` / `--out:`, `--passL:`, `-d:release`, `--opt:speed`, and `--nimcache:` all work as expected.

---

## Measured Performance (`x86_64` Linux, GCC 12.2.0, n = 5 median)

Full methodology, phase breakdowns, and charts live in [`pedro_notes/rfc_cranelift_backend.md`](../../pedro_notes/rfc_cranelift_backend.md).

| Workload | Mode | `nim c` Cold (ms) | `nim clif` AOT Cold (ms) | `nim clif` JIT Cold (ms) | Full Cold Speedup | Backend Codegen Speedup (GCC vs `nimclif`) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `hello` (5 C TUs) | debug | 1,416.3 | 795.7 | 799.5 | 1.78x | 13.3x (745.3 vs 56.1 ms) |
| `hello` (5 C TUs) | `-d:release` | 2,709.8 | 785.1 | 839.5 | **3.45x** | **32.7x** (1,950.6 vs 59.7 ms) |
| `med_app` (15 C TUs) | debug | 2,281.9 | 1,713.4 | 1,662.1 | 1.37x | 8.0x (1,045.0 vs 130.7 ms) |
| `med_app` (15 C TUs) | `-d:release` | 4,144.5 | 1,622.3 | 1,628.7 | **2.55x** | **13.9x** (2,331.5 vs 167.2 ms) |
| `large_app` (18 C TUs) | debug | 2,553.4 | 1,909.6 | 1,716.1 | 1.49x | 4.6x (950.3 vs 205.4 ms) |
| `large_app` (18 C TUs) | `-d:release` | 4,046.4 | 1,803.9 | 1,706.0 | **2.37x** | **10.1x** (2,573.6 vs 254.8 ms) |

Runtime on `large_app` (median of 10 runs): `nim c` debug **5.8 ms**, `nim clif` AOT debug/release **4.7 ms**, `nim c` `-d:release` **3.8 ms**.

---

## Architecture & Verification

```
Nim AST (sem + transf + liftdestructors, --mm:orc --exceptions:goto)
  └─ compiler/clifabi.nim + compiler/clifir.nim + compiler/clifgen.nim
       └─ <nimcache>/<proj>.nclf  (NCLF v1 compact binary IR)
            └─ bin/nimclif (Rust, tools/cranelift/, Cranelift 0.139.1)
                 ├─ AOT: cranelift-object -> .clif.o -> gcc link -> ELF64 binary
                 └─ JIT: cranelift-jit    -> in-memory execution (zero linker)
```

Header-macro / inline-C imports (`{.header.}`) are automatically isolated into a tiny content-hashed C shim (`.o` for AOT, `.so` loaded via `dlopen` for JIT) cached in `nimcache`.

### Running the test suite

```sh
mise run cranelift-test
```

Verified differential parity against `nim c`:
- **12/12** Rust crate unit & end-to-end tests (`cargo test --release`)
- **24/24 (100%)** core differential suite (`t01`–`t12`, both debug and `-d:release`, AOT and JIT with `--clifVerify:on`)
- **71/76 (93.4%)** across core + 8 upstream Nim test suites (`generics`, `tuples`, `controlflow`, `sets`, `enum`, `objects`, `exception`, `closure`), with **0 IR verifier errors** and **100% AOT/JIT parity**.

---

## When to Use `nim c` Instead (Known v1 Limits)

Switch to `nim c` for:
- Final production/release binaries and CI verification (`mise run build`, Testament suites).
- Non-Linux or non-`x86_64` targets (e.g., ARM64, macOS, Windows, WASI).
- Legacy GC modes (`--mm:refc`) or `--exceptions:setjmp` / `--exceptions:cpp`.
- Programs using closure iterators (`{.closure.}` iterators), nested `raise` inside `except` within an enclosing `finally`, inline `asm`, `parallel:` (`nkParForStmt`), or arbitrary `{.emit.}` C blocks.
