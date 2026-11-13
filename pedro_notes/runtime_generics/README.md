# Runtime, Unicode, and static-inference investigations

Investigated on 2026-11-10. Investigation only: the compiler and standard-library
sources were not changed. These notes extend the five original reports in
`/bprojs/nim_agent_guides/DEFECTS.md`; they do not replace their historical record.

## Findings

| Original report | Finding at the requested checkout | Detailed report |
| --- | --- | --- |
| NIM-CHANNEL-001 | Pending move-owned elements are discarded without destruction in the built-in channel's ARC/ORC close path. | [Channel ownership](channel-ownership.md) |
| NIM-ASYNC-001 | `withTimeout` removes unrelated observers both when installed and when its timer wins. Two wrappers can disagree about a source which completed before either deadline. | [Timeout observers](timeout-observers.md) |
| NIM-UTF8-001 | The validator accepts overlong sequences, surrogate encodings and scalar values above the Unicode maximum. The failure includes F5–F7 leading bytes. | [UTF-8 validation](utf8-validation.md) |
| NIM-GENERIC-001 | Literal and range-typed static arguments retain different type identities. More seriously, static subrange constraints accept values outside both bounds in three call forms. | [Static arguments](static-arguments.md) |
| NIM-GENERIC-002 | Inverse multiplication divides by a zero factor. A sibling inverse-division branch also divides by zero when its right-hand side is zero. | [Static equations](static-equations.md) |

## Reproduction identities

| Role | Source revision | Compiler | Explicit standard library |
| --- | --- | --- | --- |
| Original guide baseline | `6c76449e4f47cdc546fee6bbbaf4d7e3c9313e04` | `/bprojs/nim_agent_guides/resources/nim/bin/nim` | `/bprojs/nim_agent_guides/resources/nim/lib` |
| Requested checkout | `a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac` | `/bprojs/nim_repo/bin/nim` | `/bprojs/nim_repo/lib` |

Both identify themselves as Nim 2.4.1. Compiler-build provenance is recorded by
the coordinator in `../compiler-build.json`. Tests use Linux amd64, the C backend,
`--threads:on`, explicit ORC or ARC, and default runtime checks. No Windows,
JavaScript, C++, or 32-bit execution is claimed.

The first current-source matrix used the same compiler binary from
`pedro_notes/.build/nim-a6e1c7df`, which misses the checkout's normal compiler
configuration lookup. That matrix remains in `results-current-custom-path.json`
as an exploratory record. `results-current.json` is the authoritative repeat
using `bin/nim`, the normal installation layout, and the explicit current library.
All meaningful expanded cases and all original repros were repeated after that
configuration correction.

## Evidence files and commands

- `results-baseline.json`: expanded cases using the original compiler/library.
- `results-current.json`: the same expanded cases using the requested checkout.
- `results-originals.json`: the original guide repros at both revisions, including
  their source hashes. IDs beginning `current-custom-path-` are superseded by the
  corresponding `current-configured-` records.
- `environment.json`: compiler versions/hashes, source hashes and repro hashes.
- `repros/`: standalone Nim sources with compile-time switches for failing and
  control cases. Generated C, executables and caches remain in ignored `.build/`.

Each JSON record includes the complete argument vector, working directory,
exit status, stdout and stderr. Successful compilation of a probe does not mean
the bug is fixed: the runtime probes print their actual and expected observations.

Run a current-checkout probe from `/bprojs/nim_repo`, for example:

```sh
mkdir -p pedro_notes/runtime_generics/.build/manual
bin/nim c -r --skipUserCfg --skipParentCfg --noNimblePath \
  --lib:/bprojs/nim_repo/lib --hints:off --mm:orc --threads:on \
  --nimcache:pedro_notes/runtime_generics/.build/manual/cache \
  --out:pedro_notes/runtime_generics/.build/manual/repro \
  pedro_notes/runtime_generics/repros/utf8_boundaries.nim
```

For a baseline comparison, replace the executable and `--lib` with the baseline
paths in the table. Add a distinct cache/output directory when running probes
concurrently. Report-specific switches are listed in the detailed notes.

## Suggested contribution sequence

1. A narrow static-equation crash guard, covering both the zero multiplication
   factor and zero inferred quotient, with ordinary inference-error tests.
2. Review and supplement the already-open UTF-8 fix, upstream PR #26650 for
   issue #19333, rather than creating a duplicate. Keep broader encoder/decoder
   semantics separate.
3. Built-in channel pending-element destruction, isolated from channel redesign
   and from the separate `nim-lang/threading` package.
4. Static subrange-value enforcement under existing issue #16969. Connect the
   related inference/normalization issues #23343 and #26426 while keeping their
   semantic decisions distinct from bounds enforcement.
5. Timeout observer ownership with a complete lifetime strategy. Isolate the
   later cleanup regression introduced by merged PR #25567; revisit the
   compatibility discussion in closed, unmerged PR #19658 before changing the
   long-standing initial callback replacement behavior.

These are suggested divisions, not implemented patches or upstream submissions.

## Review

The concepts investigator independently replayed the static-argument
identity/range cases with current `bin/nim` and reviewed the source explanation.
That cross-check agreed with the separation between value-range enforcement and
normalization policy; its record is `../concepts/static-arguments-cross-check.json`.
