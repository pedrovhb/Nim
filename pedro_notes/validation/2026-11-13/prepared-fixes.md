# Revalidation of the six prepared Nim changes

Recorded on 2026-11-13. The three existing code fixes still reproduce against
upstream `b27dcb4f7` (Nim 2.4.2), and the integrated fork passes the focused
regressions. The three documentation corrections agree with current behavior.

## Executables and source selection

The pristine executable was `/bprojs/nim_repo/bin/nim-upstream`, SHA-256
`7ba391fc67db32f63bb213a3b42c298f5d56b51879b8ade46bfd0c8d8908f4b1`.
Channel baseline checks ran before the library patch was imported; its source
hash is in the upstream record. Later channel checks used this same executable
with an explicit `--lib:/bprojs/nim_repo/lib` pointing at the integrated
library. Documentation probes also used this current upstream executable.

Compiler-source fixes were checked with `/bprojs/nim_repo/bin/nim-pedro`,
SHA-256 `66ea98bfdea649b2a12840444d59817d3716da36d661b666a5b4196c97fac43f`.
This candidate includes the six imported fixes and the coordinator's in-flight
lifecycle changes. Its printed Git revision predates those uncommitted source
changes; the coordinator retained the actual source snapshot. These results
are not presented as a clean-source bootstrap of the final fork.

## Focused comparisons

| Area | Pristine result | Integrated result |
| --- | --- | --- |
| Static arithmetic inference | Three rejection modes and the combined arithmetic file crash with `DivByZeroDefect` | Three intended inference diagnostics; combined arithmetic controls pass |
| VM `execCmdEx` strings | Stdin, working-directory and combined modes fail their static assertions | All three pass; existing danger-feature test, disabled-feature rejection and missing-directory VM/native controls also pass |
| Pending channel destruction | Ownership and effect checks fail under both ARC and ORC | C/C++ × ARC/ORC ownership, ARC/ORC effects, MPMC ORC/refc and tryRecv refc all pass |
| Concept subset wording | Existing behavior selects the narrower concept | Current probe prints `SizedReadable`; corrected manual renders |
| Import search wording | Existing resolver behavior is first match with source-local precedence | Four current controls print exactly the recorded expected outputs |
| `completeStruct` ABI wording | Size checking has the documented limits | Good layout compiles; bad layout is rejected by size assertions; corrected manual renders |

There are **11 expected negative baseline cases**, **11 matching integrated
compiler cases**, and **17 matching integrated library/documentation cases**.
Some cases intentionally expect compilation failure; success means the exact
expected diagnostic or assertion behavior occurred. The arithmetic file's
first block itself contains the zero-inference regression, so its baseline
crash is expected; the evidence preserves the initial expectation correction.

The rendered manual was inspected for both changed paragraphs. Existing
warnings concerned list indentation and the `nimversion` substitution,
outside the edited paragraphs.

## Focused Testament categories

All category commands explicitly selected `bin/nim-pedro`. A private PATH
shim also directs test subprocesses invoking `nim` to that same executable.

| Category | Passed checks | Failed | Declared skips |
| --- | ---: | ---: | ---: |
| compilerapi | 7 | 0 | 0 |
| statictypes | 26 | 0 | 0 |
| concepts | 56 | 0 | 1 |
| macros | 118 | 0 | 1 |
| vm | 147 | 0 | 0 |
| Total | **354** | **0** | **2** |

The declared skips were `tests/concepts/tswizzle.nim` and
`tests/macros/tmacro7.nim`. The compiler API category includes the then-current
unwind, disposal and imported-global regressions. Such tests compile compiler
modules from the working source tree; ordinary macro/VM tests exercise the
frozen candidate executable. A later review strengthened truly boxed-value
unwind coverage, so this category result does not replace the focused check
for that later adjustment.

The first attempt to start Testament found no `libcrypto.so` in the process's
library search path and executed no tests. The existing installed OpenSSL
directory was then supplied to the validation process only. Startup evidence
is retained separately. Testament's `--help` intentionally exits 1 after
printing usage; that was a startup check, not a test failure.

## Reproduction evidence

- [Pristine baseline commands and output](prepared-fixes-upstream.json)
- [Integrated compiler commands and output](prepared-fixes-fork.json)
- [Library, documentation and render checks](prepared-fixes-current.json)
- [Category commands, counts and timings](focused-testament-summary.json)
- [Testament build](focused-testament-build.json)
- Per-category output is retained in `testament-compilerapi.json`,
  `testament-statictypes.json`, `testament-concepts.json`,
  `testament-macros.json` and `testament-vm.json`.

All caches and generated binaries are isolated under the adjacent `.build/`
directory. No historical worktree or upstream compiler checkout was modified
by this validation lane.
