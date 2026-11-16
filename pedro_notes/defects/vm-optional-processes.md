# VM process dependencies cannot be excluded from an embedding build

## Symptom

A browser embedding needs the compiler frontend, VM, filesystem and exception
operations, but cannot execute host OS processes. Building with `nimcore`
retained process-launch dependencies, including `posix_spawnp`, which the tested
Emscripten SDK does not supply. The lab initially selected the `useFork` stdlib
implementation because its unsupported-operation stub was linkable.

The previous audit verified narrow direct and linker-wrapped `posix_spawnp`
shims, with strict undefined-symbol checks. Those resolve a compatibility
symbol but retain process code and do not establish a VM-level capability
contract.

## Change

Add the opt-out host-build define `nimNoVmProcesses`. Ordinary compiler builds
retain their existing behavior. A build with the define excludes the native
process implementation and reports:

```
VM process execution is unavailable in this build
```

The shared `opGorge` entry covers the VM gorge opcode and `gorgeEx` callback.
The separately registered `execCmdEx` callback and the full NimScript `rawExec`
callback use the same diagnostic, including source location. Native `osproc`
imports and implementations are excluded at compile time from these paths;
a runtime boolean alone would preserve the link dependencies.

Existing command-check behavior remains unchanged. Pure VM operations,
exceptions, source reads and the selected source configuration are unaffected.
This is a build capability, not a new per-session permission system.

## Regression and validation

`tests/compilerapi/tnimeval_processes.nim` builds with and without the opt-out.
It exercises actual `staticExec`, `gorgeEx`, `execCmdEx` and default NimScript
`exec` calls. Enabled controls run successfully; disabled controls require the
specific diagnostic. Arithmetic, handled exceptions, `staticRead` and the
command-check opcode control continue to work.

Before the change, the opt-out define was ignored and the disabled regression
failed because a process was executed. Both final build configurations pass.
Full browser linking without `useFork` or a missing-symbol shim is a separate
lab integration check; the native regression alone does not establish it.
