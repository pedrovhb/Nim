# Structured diagnostic hooks leak fatal stdio, misreport promoted `warningAsErrors` severity, and omit `TMsgKind`

## Symptom and expected behavior

Embedded compiler hosts (`nimrepl`, `nimquery`, WASI hosts) install structured
diagnostic callbacks and set `conf.m.errorOutputs = {}` to capture all compiler
diagnostics without leaking text to host stdout/stderr. Three issues broke this
contract in `compiler/msgs.nim`:

1. When `msg in fatalMsgs` (such as `{.fatal.}` / `errFatal`), `liMessage`
   unconditionally forced `conf.m.errorOutputs = {eStdOut, eStdErr}`, leaking
   fatal messages directly to stdout/stderr even when the host had silenced
   `errorOutputs` and installed a structured hook.
2. When a warning or hint was promoted via `conf.warningAsErrors`, `liMessage`
   switched the formatted title and color to `ErrorTitle`/`ErrorColor`, but left
   `sev` as `Severity.Warning` or `Severity.Hint`. Structured hooks therefore
   misclassified fatal `--warningAsError` diagnostics as non-errors.
3. `ConfigRef.structuredErrorHook` only receives the formatted message string
   with `[HintName]` concatenated (`s & kindmsg`), discarding the typed
   `TMsgKind` enum and requiring brittle string parsing.

Embedded hosts should keep `errorOutputs = {}` silenced on `fatalMsgs` when a
structured hook is installed, receive `Severity.Error` for promoted
`warningAsErrors` warnings/hints, and be able to opt into a typed hook carrying
`TMsgKind` and the un-suffixed message while preserving 100% backward
compatibility for `structuredErrorHook`.

## Source-level cause

In `compiler/msgs.nim` (`liMessage`):
- Lines 587–590 unconditionally overwrote `conf.m.errorOutputs = {eStdOut, eStdErr}`
  whenever `msg in fatalMsgs`.
- Lines 608–621 omitted `sev = Severity.Error` inside the
  `if not ignoreMsg and msg in conf.warningAsErrors:` branches.
- Lines 632–633 only invoked `conf.structuredErrorHook(conf, info, s & kindmsg, sev)`.

## Repair

- `compiler/options.nim`: added optional
  `structuredErrorHookEx*: proc (config: ConfigRef; info: TLineInfo; msgKind: TMsgKind; msg: string; severity: Severity) {.closure, gcsafe.}`
  on `ConfigRef`.
- `compiler/msgs.nim`:
  - Guarded the `fatalMsgs` `errorOutputs` override with
    `conf.structuredErrorHook == nil and conf.structuredErrorHookEx == nil`
    (preserving CLI non-gag behavior for bugs #7080 and #18278).
  - Set `sev = Severity.Error` when `not ignoreMsg and msg in conf.warningAsErrors`
    for both warnings and hints.
  - Invoked `conf.structuredErrorHookEx(conf, info, msg, s, sev)` when installed,
    keeping `conf.structuredErrorHook` untouched.
  - Avoided printing unstructured context lines in `writeContext` when
    `structuredErrorHookEx` is installed.

## Validation

Added `tests/compilerapi/tstructured_diagnostics.nim` covering:
- Backward compatibility of `structuredErrorHook` alongside `structuredErrorHookEx`.
- `Severity.Error` promotion for both warnings and hints in `warningAsErrors` while preserving original `TMsgKind`.
- Silenced `errorOutputs == {}` preserved across `errFatal` under `structuredErrorHookEx`, `structuredErrorHook`, and both together.

Verified with:
```sh
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_test_cache tests/compilerapi/tstructured_diagnostics.nim
```

## Remaining limitations

CLI hosts without structured hooks retain the original `fatalMsgs` stdout/stderr
override so `{.fatal.}` inside `tryConstExpr` remains visible on CLI runs.
