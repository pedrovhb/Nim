# Forward workingDir and input through the VM execCmdEx callback

## Symptom and cause

Compile-time or embedded-VM `std/osproc.execCmdEx` calls silently ignore their
`workingDir` and `input` strings. Native calls honor those arguments. The VM
callback in `compiler/vmops.nim` forwards the command and options but omits
argument slots 3 and 4.

The fix passes `a.getString(3)` as `workingDir` and `a.getString(4)` as `input`
to the existing native implementation. It keeps options, result conversion,
default arguments and the `vmopsDanger` feature gate. The `env` argument in
slot 2 remains unsupported; this is not a claim of complete API parity.

## Original change and reproduction

Original commit: `0b72bbb06d11cb89f147cd9e0d6b477e0bb9c392` on
`fix/vm-execcmdex-strings`, based on
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. It changes
`compiler/vmops.nim` and adds `tests/compiler/tvmexeccmdex.nim`.

Compile and run the test in each of its three modes:
`-d:nimVmProcessInput`, `-d:nimVmProcessWorkingDir`, and
`-d:nimVmProcessCombined`. Its driver builds a native helper and a probe using
the compiler under test, then checks the same calls both in a `static` block
and at native runtime. Fixtures include a directory containing spaces,
multi-line stdin, default/empty strings, explicit options and exit code 7.

## Validation record

Historical validation on **2026-11-10**, at the original base and prepared
commit: all three modes failed the baseline static assertions and passed on
the patched compiler. Existing `tests/vm/tvmopsDanger.nim` passed. Controls
confirmed rejection with the feature disabled and the native error behavior
for an invalid working directory. This was Linux validation with a direct
compiler build, not a full bootstrap or cross-platform suite.

Fresh validation on **2026-11-13** compared upstream `b27dcb4f7` (Nim 2.4.2)
with the integrated `bin/nim-pedro` candidate. All three upstream argument
modes failed their expected static assertions; all three passed with the
integrated compiler. The existing `tvmopsDanger` test, missing-directory VM
error, native missing-directory control and disabled-feature rejection also
matched expectations: **7/7 integrated checks**. The fresh evidence records
the candidate's SHA-256 and its exact build-state caveat.

## Evidence

- [Original change and scope](../prepared_prs/vm-execcmdex-strings.md)
- [Historic regression commands](../prepared_prs/vm-execcmdex-strings/regression.json)
- [Testament validation](../prepared_prs/vm-execcmdex-strings/testament.json)
- [Feature and error controls](../prepared_prs/vm-execcmdex-strings/controls.json)
- [Independent review](../prepared_prs/vm-execcmdex-strings/review.md)
- [Fresh upstream failures](../validation/2026-11-13/prepared-fixes-upstream.json)
- [Fresh integrated-compiler checks](../validation/2026-11-13/prepared-fixes-fork.json)
