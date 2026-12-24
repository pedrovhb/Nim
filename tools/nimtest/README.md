# nimtest

Run a directory of trusted Nim tests with one native build per compatible group and an optional resident Nim VM.
Use `--serve` for repeated edits and `--changed HEAD` to select tests affected by a Git diff.

## Quick start

Use Python 3.11 or later on Linux, this fork's compiler with its corresponding library and compiler sources, and a native C toolchain.
The following commands start at the root of a project with `tests/` and a `nim` executable on `PATH`.
Set `tools` to this directory.

```sh
tools=/path/to/Nim/tools/nimtest
bash "$tools/build.sh" "$(command -v nim)"
python3 "$tools/nimtest.py" tests
python3 "$tools/nimtest.py" --filter 'arithmetic/*' --json tests
python3 "$tools/nimtest.py" --changed HEAD --list
```

The build script creates the worker in `${XDG_CACHE_HOME:-$HOME/.cache}/nimtest/worker`.
To choose another location, pass the output path as a second argument and use `--vm-host PATH` or `NIMTEST_HOST`.
If the compiler executable lives outside its source tree, set `NIMTEST_SOURCE` to the directory containing `compiler/` and `lib/`.
Rebuild and restart the worker after changing the compiler or its library.
Without an installed worker, hybrid mode runs opted-in pure modules with `nim e`.

For example, save this as `tests/tmath.nim`.

```nim
# nimtest: vm
import nimtest

suite "arithmetic":
  setup:
    var n = 41
  test "increment":
    inc n
    check n == 42
  test "empty range":
    var visited = false
    for i in 1..<1: visited = true
    check not visited
```

Use `import nimtest/unittest` as the replacement import for suites using the supported `std/unittest` subset.
It provides `suite`, `setup`, `teardown`, `test`, `check` (including blocks), `require`, `fail`, `skip`, `checkpoint` and single-type `expect`.
Cases register closures on import.
The generated driver invokes each selected closure, records its first failure and continues with the next case.
`require` stops the current case.
For scalar equality, the failure record contains both operands, evaluated once.
For other checks the failed expression is reported.
Original `std/unittest` files can run unchanged as native modules, including suites that require the standard formatters.
The shim does not implement custom formatters, JUnit export or environment-based filtering.

## Routing

Positional files and directories are interpreted relative to `--root`, which defaults to the current directory.
Pass a directory to discover `t*.nim` recursively.
With no paths the runner searches `tests/`, or the project root when there is no `tests/`.
Each ordinary module counts as one test. Each `nimtest` case counts separately.
Use `--filter` with `*` and `?` on names, `suite/name` or ordinary filenames.
No matching cases is a nonzero result except in `--list` mode.

| Declaration | What runs |
|---|---|
| No declaration or `# nimtest: native` | Import the file into a native driver. Use this for silent top-level assertions and ordinary native libraries. |
| `# nimtest: vm` | Opt in to pure evaluation. A capability scan can route to native before execution. |
| `# nimtest: {"route":"reject","message":"type mismatch","line":8}` | Run `nim check --errorMax:1` and require exit 1 with the expected diagnostic. |
| `# nimtest: {"route":"isolated","exit":3,"stdout":"done\n"}` | Compile the file as its own main program, run it separately, and compare exact output and exit. |

Put the declaration on its own line within the first ten lines of a file.
For unmodified sources, pass a JSON file with `--manifest PATH`.
Paths inside the plan are relative to the project root.
Manifest fields override file declarations.

```json
[
  {"path":"tests/tmath.nim","route":"vm"},
  {"path":"tests/tffi.nim","route":"native"},
  {"path":"tests/tbad.nim","route":"reject","message":"type mismatch","line":8},
  {"path":"tests/texit.nim","route":"isolated","stdin":"a\n","stdout":"done\n","stderr":"","exit":3},
  {"path":"tests/tmode.nim","route":"isolated","flags":["-d:special"],"args":["--probe"]}
]
```

`reject` checks the diagnostic file basename, a nonempty message substring and optional `line` and `column` values.
Specify `file` for a diagnostic from another module.
Use it only for semantic errors that should occur under `nim check`.
`when defined(nimcheck)` can change behavior.
Use Testament for backend rejects, custom commands and complex matrices.
For isolation, omitted streams default to empty and `exit` defaults to zero.
A negative exit value represents a POSIX signal, for example `-15` for SIGTERM.
Cases requiring exact process streams, inputs, crash behavior or special flags should be isolated.
An individual manifest may select one flag combination per file.
Use a separate invocation per additional combination.

The native driver preserves an ordinary project's `nim.cfg` and `config.nims` by compiling from standard input in the test directory when those configs are present.
Files with per-file configuration or `isMainModule` use standalone execution.
The DSL requires a generated driver, so it rejects per-file configs and standalone entry points.
Use explicit `--path DIR` entries for additional import directories.
The default generated driver uses the project root, `src/`, the runner library and the compiler's standard library.
Unconfigured generated drivers skip user and parent configuration and automatic Nimble paths.
Pass `--flag=-d:release` or other project flags to select a native configuration.
Test code must not rely on a specific module initialization order, on being the program's entry point, on command-line arguments, or on printing during a batch.

`--mode native` bypasses the VM.
`--mode script` runs VM-eligible sources through `nim e`.
`--nim PATH` accepts either a Nim compiler or a wrapper implementing `nim c`, forwarding `check` and `e` when needed.
Native code is compiled and run in separate steps.
`--jobs` bounds parallel C jobs, and `--shards` splits a compatible native group into independent importing drivers with the jobs divided among them.
Each group runs serially unless divided into shards.
`--cache DIR` overrides the generated driver and object directory.
Use a dedicated cache directory.

## Repeated edits

```sh
python3 "$tools/nimtest.py" --serve --quiet --manifest plan.json
```

Wait for `{"ready":true}`.
Write one JSON request per line and read one JSON reply.
For example, submit `{"id":1}` after an edit or `{"id":2,"filter":"arithmetic/*"}` to narrow a run.
`paths`, `manifest`, `filter` and `changed` override the corresponding discovery inputs for one request.
`paths` and `manifest` are mutually exclusive.
Close stdin to stop the session.

The server responds with `id`, `code`, `stdout`, `stderr` and `report`.
Inspect `code` on every reply. Zero means the selected checks completed successfully.
`report.counts` includes `total`, `passed`, `failed`, `skipped`, `vm`, `script`, `native`, `reject` and `isolated`.
`report.cases` is sorted by file, line and name.
`report.fallbacks` identifies capability and configuration decisions.
Infrastructure errors can return `report.error` without case counts.
One-shot `--json` emits the same report, while `--quiet` is silent on success.
Use `--trace` to include captured subprocess or worker streams in the report.

`--changed BASE` walks reverse dependencies from the combined working tree and index diff against `BASE`, including untracked files.
The selector recognizes ordinary imports, bracket groups, aliases, `from` and includes.
New or deleted paths, configuration changes and non-Nim edits broaden the selection.
Known dynamic constructs or unresolved dependencies retain the affected tests conservatively.
The index is a local source scan. It cannot prove that a macro, a custom build step, a symlink, a package update or an environment read has no other input.
Use a full run when dependencies extend beyond this model.

## VM limits

Use VM opt-in only for deterministic, side-effect-free modules.
Ordinary imports, FFI, process operations, unsupported library imports, pointer operations, native-only language features and custom flags may select native before execution.
An unexpected assertion, type error, failed evaluation or missing completion record is a failure.
The runner does not retry an already executed failure on another backend.
Pure evaluation can differ from native code under `when nimvm` or `defined(nimscript)`.
The VM host starts with only `system` and `std/macros` warmed, resets before each run and reloads project files.
It retires after an error or 256 requests and performs a full host collection every 64 requests.
It applies a 50-million VM step budget and a 128 MiB VM heap budget.
`--timeout` sets the external process or worker request deadline in seconds.
These controls are for trusted local tests. Compilation, NimScript and native tests can execute arbitrary project code.

## Verify the runner

```sh
NIM="$(command -v nim)" NIMTEST_HOST="${XDG_CACHE_HOME:-$HOME/.cache}/nimtest/worker" \
  python3 "$tools/test_runner.py" -q
```
