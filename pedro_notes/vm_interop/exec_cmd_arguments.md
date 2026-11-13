# NIM-VM-EXEC-001 — compile-time execCmdEx drops arguments

## Finding and reproductions

Confirmed on both the original `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` and requested `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` source/compiler pairs. This is a mechanical omission in an optional compiler VM callback, with some nontrivial work needed to support the environment argument correctly.

The unchanged [reproducer](repros/execcmdex_arguments.nim) evaluates one procedure at compile time and at runtime. Commands, versions, output, and diagnostics are retained in [baseline](results/baseline-execcmdex.json) and [current](results/current-execcmdex.json) results. Enable `--experimental:vmopsDanger`; the normal compiler does not require libffi for this callback.

Observed with current sources:

```text
compile-time: (directory: "/ext/bulk/compress/projs/nim_repo", input: "", environment: "")
runtime:      (directory: "/ext/bulk/compress/projs/nim_repo/pedro_notes/vm_interop/repros", input: "payload\n", environment: "provided\n")
```

The trailing newline at runtime is native `execCmdEx`'s line-based output collection, not the defect. The substantive differences are the selected directory, supplied standard input, and supplied environment. All commands terminate without external network access; `cat` receives EOF when no input is provided.

## Causal source path

- `lib/pure/osproc.nim::execCmdEx` accepts five parameters: command, options, environment, working directory, and input. It passes the environment/directory to `startProcess`, writes supplied input, closes stdin, and collects output.
- `compiler/vmops.nim::registerAdditionalOps` registers `stdlib.osproc.execCmdEx` only when `vmopsDanger` is enabled.
- That callback reads slot 0 through `getString`, slot 1 through `getNode(...).fromLit(set[ProcessOption])`, and invokes native `osproc.execCmdEx(command, options)`.
- Slots 2–4 are never read, so the native defaults replace all three arguments.

There is no ambiguity about whether the argument expressions reached a different overload: the named arguments are accepted by the language and the registered callback intentionally replaces this very routine.

## Fix considerations and scope

Forwarding `workingDir` and `input` is localized: both are string arguments supported by the callback accessor. Preserve the existing options and the tuple result format.

The environment is a `StringTableRef`, not a flat string. `compiler/vmconv.nim::fromLit` currently supports sets only. A robust bridge must turn VM-managed table state into an independent native table while preserving nil versus an explicitly empty table, its case mode, and entries. A blind pointer cast would treat VM memory/ownership as a native Nim ref and is inappropriate. Depending directly on the private `StringTableObj` field layout also creates an avoidable coupling unless that is an accepted compiler/stdlib convention.

Two defensible implementation scopes should be discussed:

1. Complete the callback's argument conversion and deliver native-equivalent handling of all five arguments.
2. Support the two straightforward strings and explicitly reject unsupported non-nil environments until the environment bridge is supplied. This is an honest intermediate behavior, but is still an API limitation and should not be described as full parity.

Neither needs a redesign of process launching, cancellation, asynchronous I/O, or the feature gate. Replacing native `execCmdEx` with a new runner would expand the change unnecessarily. The native routine's documented large-input pipe limitation is separate.

The semantic policy is already explicit: these operations require `vmopsDanger`. Honoring an argument should not require broadening the set of operations available without that flag. Preserve exception and exit-code behavior and avoid using global `chdir` or environment mutation to emulate per-process arguments.

## Suggested PR and regression coverage

One focused VM callback-fidelity PR, separate from object conversion and FFI-pointer work. If environment support needs a reusable conversion interface, establish that interface in a small dependency PR or make explicit rejection a separately documented intermediate change.

A targeted test should compare runtime and compile-time observations for each argument independently, then in combination. Cover nil and empty environments, a distinct working directory, a missing directory error, empty and nonempty stdin, nonzero child exit codes, and the existing options behavior. Use a small host helper or platform-conditioned commands rather than requiring arbitrary shells on every target. Retain a negative test for the feature gate. This round ran the Linux reproduction and its native control; it did not execute the proposed cross-platform regression matrix.

