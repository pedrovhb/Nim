# nimfast

`nimfast` experiments with the native C stage of `nim c` on Linux x86-64.
It reruns the Nim frontend, asks it for a complete C build manifest, reuses verified object files, compiles misses in parallel and runs the linker every time.
Use it with a trusted local project, compiler, SDK and cache.

## Run

Use Python 3.11 or later, this fork's matching compiler and library, and either Clang with `ld.lld` or a compatible TinyCC.
The driver uses only the Python standard library.

```sh
export NIMFAST_NIM="$PWD/bin/nim-local"
python3 tools/fastbackend/nimfast.py c --skipUserCfg --parallelBuild:8 \
  --nimcache:build/demo-cache --out:build/demo tests/stdlib/t9566.nim
./build/demo
```

For a runner that takes the compiler as an executable path, install the standalone script in an ignored output directory.

```sh
install -Dm755 tools/fastbackend/nimfast.py build/nimfast
NIMFAST_CC=tcc build/nimfast c --skipUserCfg --out:build/demo tests/stdlib/t9566.nim
```

The example prints `as expected` when run. Substitute a project's actual `.nim` entry point to build it.
For a packaged copy, invoke the supplied `nimfast` directly.
The examples use `--skipUserCfg` to isolate toolchain flags.
In particular, TinyCC's built-in linker rejects GNU options such as `-Wl,--no-as-needed`.
Use Clang/LLD when the project or user configuration needs those options.

| Setting | Meaning |
|---|---|
| `NIMFAST_NIM` | Real compiler executable, default `nim` from `PATH`. An absolute path avoids ambiguity when a runner changes directory. |
| `NIMFAST_CC` | `clang` selects Clang and LLD by default. `tcc` opts into TinyCC, emulated TLS and the C11 atomic mappings below. |
| `NIMFAST_CACHE` | Dedicated object store. The default is `.nimfast/store` under the selected nimcache. Older object versions accumulate until you remove the private store between runs. |
| `NIMFAST_LOG` | Optional JSON Lines file with one event per request. Native events give hit and compile counts, the number of preprocessing checks and stage times. Delegated commands identify their route. |
| `--nimcache:PATH` | Keep generated C and the Nim manifest here. Without this option the driver uses a private project/profile directory under `XDG_CACHE_HOME` or `~/.cache`. |
| `--out:FILE`, `-o:FILE` | Select the output executable. The linker recreates it even on an all-hit build. |
| `--parallelBuild:N` | Use up to `N` workers. Zero or omission uses CPU affinity. A single worker respects manifest order. Otherwise the largest C files go first, retaining the original link order. |
| `--forceBuild:on`, `-f` | Explicitly bypass all object hits for this build. |

## Scope and observable differences

The accelerated command is `c` or `compile`, followed by options and one `.nim` file.
Run the executable separately and only on a zero compilation status.
Non-C commands such as `check`, explicit compiler selection, cross targets, `--app`, `--ic`, `-r`, `--compileOnly`, script generation and several specialized workflows pass directly to the real compiler.
Those commands retain the underlying compiler's behavior, including its cache policy.

Internally, `--compileOnly --forceBuild:on` makes Nim emit a complete manifest and regenerate C on every call.
This disables the extra classic codegen child and the `nimBetterRun` shortcut in the supported path.
Config scripts can observe the changed command and run count. Compile-time tools can also observe the selected compiler, defines, options and nimcache directory.
The prototype consumes this fork's `D20260925T120000` manifest format.
Unrecognized C commands, foreign `.compile` inputs or special link layouts use `nim jsonscript` to replay the full manifest.
Non-standard scripts that switch modes, change output names or replace the manifest may be rejected.
Support for the plain native path does not imply support for arbitrary shell syntax.

On a direct build, C objects live in the private store or in per-request scratch space.
The generated JSON is an input to the driver. It does not describe an installed set of conventional `.o` files.
Applications that inspect those paths, require generated side files or depend on archive member names should use the ordinary compiler.
Treat a failing status as authoritative. A previously built executable can still exist after an error.
Native compiler and linker messages are passed through, and a compilation that emits output is never cached.
Unquiet progress messages, C error formatting, object paths and program identity can differ from the stock driver.

TinyCC enables `--tlsEmulation:on` and maps `__atomic_load_n` and `__atomic_compare_exchange_n` to TinyCC's `<stdatomic.h>` macros through `--passC`.
It retains the default ORC allocator.
The compare operation selects the weak or strong form and forwards the success and failure memory orders.
The mappings apply to the whole generated build. Compiler-dependent `when` branches, native TLS, arbitrary C libraries and sanitizer modes need explicit compatibility checks.
Use the target's normal compiler for production verification.

## What the cache checks

The direct key includes generated C bytes, ordered C arguments, resolved C executable path and contents, current directory, environment and the names under mutable include roots.
The supported direct mode assumes an immutable Nix compiler and SDK closure.
It scans the generated-source directory and each `-I` tree to catch newly appearing higher-priority headers, including nested paths.
Adding or removing an unrelated path there can invalidate a broad set of objects.
The scan excludes the driver's reserved storage, log and executable output.

Mutable toolchains, extra include-path environments, symlinks and oversized search trees trigger a fresh `-E` check on every candidate.
Direct and preprocessed records use separate keys.
Both paths use `-MD -MF` to collect the selected dependencies and verify their contents, the record checksum and the object checksum before reuse.
Unrecognized dependency files, uncertain headers, volatile inputs and noisy compilations fall back to the newly compiled object without publishing it.
An older matching version can be reused after reverting an edit.

Keep sources, include roots, toolchain and environment stable during an individual request.
`flock` serializes cooperating requests using the same nimcache.
Other tools and editors do not take that lock. Do not let different builds share writable generated paths or executable outputs concurrently.
The object store, its `records` and `objects` directories, `.nimfast`, the executable and the log must be private build products, never source inputs or include targets.
Do not put a separate direct-mode object cache or an opaque wrapper with untracked input dependencies ahead of the selected compiler.
A wrapper that supplies stale objects cannot be repaired by inspecting the downstream build.
The driver does not trace arbitrary environment mutation, generated includes outside the search model, assembler file reads, nested tool invocations or compiler plugins.

## Verification

The checks need GCC to build a test compiler shim, plus the compiler profile being tested.
They use temporary directories and exercise header edits, shadowing, changed flags, version returns, damaged artifacts, compiler replacement, repeated diagnostics and delegation.

```sh
python3 tools/fastbackend/verify.py --nim "$NIMFAST_NIM" --profiles clang tcc
```

For the packaged copy run `python3 verify.py --driver ./nimfast --nim "$NIMFAST_NIM"`.
