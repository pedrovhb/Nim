# Default interpreter constructs an incomplete NimScript environment

## Symptom and reproducer

`createInterpreter` defaults to the `nimscript` source symbol, but importing
`std/os` fails with an undeclared `cmpic` in `ospaths2.nim`. Replacing that one
helper exposed the next missing name, `getCurrentDir`. The problem is the
environment initialization, not individual missing standard-library helpers.

`tests/compilerapi/tinterpreterospaths.nim` imports `std/os` through the public
embedding API and checks actual path comparisons, normalization, current
directory, absolute paths, and environment defaults. A comparison configuration
selects the case-insensitive path branch. Ordinary source and real command-line
NimScript provide controls.

The defect is present at maintained source `557100b14`. Its default constructor
defines `nimscript` but neither defines `nimconfig` nor installs the system
callbacks expected by the NimScript standard-library branches.

## Cause and repair

Ordinary OS declarations are intentionally omitted when `nimscript` is defined.
Their replacements are declared by `system/nimscript`, included under
`nimconfig`. Many replacements have placeholder bodies and require the real
callbacks previously installed only by `scriptconfig.setupVM`. Adding the
second define alone can therefore silently return empty/default values.

Extract those existing callbacks into `scriptconfig.registerNimScriptOps`.
`setupVM` continues to construct the same complete command-line environment.
The public embedding constructor now pairs `nimscript` with `nimconfig` before
compiling system and registers the same callbacks when operation registration
is enabled. Ordinary source configuration is unchanged. `registerOps = false`
continues to leave callback registration to the embedding host.

The retained-session lab can call the same compiler-owned installer. It no
longer needs to emulate NimScript operations or switch source mode to bypass
this defect. No standard-library helper substitutions are part of this fix.

## Validation and limits

The focused regression verifies values from real callbacks, so merely exposing
placeholder declarations cannot pass. The command-line NimScript controls and
ordinary source control exercise the same comparisons and environment values.
Validation commands and outputs are retained with the embedding-repairs run.

This establishes the complete existing NimScript callback environment. It does
not make unsupported host operations available in WebAssembly; process support
is a separate build capability. It does not invoke `runNimScript` or apply its
temporary compiler-configuration memory-manager transitions to an embedding
session.
