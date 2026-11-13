# Document first-match imports and the source-file directory

## Symptom and correction

The compiler guide claims that duplicate matching files produce an ambiguity
error, while its own example and the resolver select the first match. It also
calls the initial lookup directory the current directory, although a bare
import/include is anchored at the source file containing that statement.

The correction states first-match lookup and the source-file anchor for a
bare name such as `x`. It does not redefine how configuration and command-line
paths are inserted, or extend that statement to `std/`, `pkg/` and explicit
relative-path forms. `rawFindFile`, `rawFindFile2`, `findModule` and the shared
import/include name-resolution path supply the source basis.

Original commit: `3414be8ae1c4b00bed88f0401152fa77126c4722` on
`docs/import-search-order`, based on
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Only `doc/nimc.md` changes.

## Reproduction and validation

Historical validation on **2026-11-10**, using the original base:

| Control | Output |
| --- | --- |
| CLI paths `first`, then `second` | `second` |
| Same paths in reverse CLI order | `first` |
| Source-local `import candidate`, invoked from another directory | `source-local` |
| Source-local `include candidate`, invoked from another directory | `source-local` |

All four compiled and ran successfully; duplicate PATH candidates caused no
ambiguity error. The reverse CLI order is an observed insertion behavior,
not a new universal path-order promise. Diff checks and independent review
passed. No full suite or documentation render was claimed.

Fresh validation on **2026-11-13** with upstream `b27dcb4f7` (Nim 2.4.2)
re-ran all four controls successfully. Their outputs exactly matched the
table above. The integrated guide contains the corrected first-match and
source-file wording; no resolver implementation changed.

## Evidence

- [Original proposed correction](../prepared_prs/import-search-order.md)
- [Exact commands and results](../prepared_prs/import-search-order/validation.json)
- [PATH fixtures](../tooling/repros/search_path/)
- [Source-local fixtures](../prepared_prs/import-search-order/local_source/)
- [Original path investigation](../tooling/nimscript_paths.md)
- [Fresh four-control validation](../validation/2026-11-13/prepared-fixes-current.json)
