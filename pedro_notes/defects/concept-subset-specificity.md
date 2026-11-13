# Correct the direction of concept subset specificity

## Symptom and correction

The manual defines `C1` as accepting a strict subset of the implementations
accepted by `C2`, then incorrectly says `C2` is the more specific concept.
The narrower accepted set belongs to `C1`, which is the preferred overload.
The correction names `C1` and removes the ambiguous match-direction wording.
It does not change the compiler or the subsequent complexity tie-breaker.

Original commit: `2bf03a20018dd0ff601683621f95cbe30b063b24` on
`docs/concept-subset-specificity`, based on
`a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac`. Only `doc/manual.md` changes.

## Reproduction and validation

Compile/run `pedro_notes/concepts/repros/subset_order.nim`. It declares
`Readable` and `SizedReadable`, with the latter requiring both `read` and
`len`; the expected output is `SizedReadable`.

Historical validation on **2026-11-10**: this probe passed on the original
base, and inspection of `conceptsMatch` and `typeRel` agreed with the corrected
wording. Diff checks and independent review passed. No documentation render
or full suite was necessary or claimed for this prose-only correction.

The correction is separate from unresolved expression-concept refinement
behavior documented in the investigation. Fresh validation on **2026-11-13**
with upstream `b27dcb4f7` (Nim 2.4.2) again printed `SizedReadable`. The
integrated manual, including this correction, rendered with `nim md2html`.

## Evidence

- [Original proposed correction](../prepared_prs/concept-subset-specificity.md)
- [Exact historic command and result](../prepared_prs/concept-subset-specificity/validation.json)
- [Concept semantics investigation](../concepts/semantics-and-docs.md)
- [Fresh compiler probe and manual render](../validation/2026-11-13/prepared-fixes-current.json)
