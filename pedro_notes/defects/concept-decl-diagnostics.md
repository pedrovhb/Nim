# Declaration `concept` mismatch diagnostics

## Symptom

Calling a routine constrained by a declaration `concept` (`tyConcept`) with a type that is missing a required proc or provides a mismatched `var`/`sink`/parameter/return/effect signature emitted only a bare `Error: type mismatch` listing the candidate signature, without stating which concept requirement failed or why.

## Root Cause

`semOverloadedCall` in `compiler/semcall.nim` already retries failed overload resolution with `efExplain` (setting `TCandidate.diagnosticsEnabled = true`) and prints `CandidateError.diagnostics` in `presentFailedCandidates`, but `enterConceptMatch` in `compiler/sigmatch.nim` did not pass a diagnostic collector into `concepts.conceptMatch`.

## Fix

- Extended `concepts.conceptMatch` (`compiler/concepts.nim`) with an optional `diagnostics: ptr seq[string] = nil` collector wired into `MatchCon` (suppressed inside `tyNot` and rolled back when a `tyOr` branch succeeds).
- When `matchSyms` fails and diagnostics are enabled, emit the failing concept name, concrete type, unsatisfied requirement signature (with `Self` and bound generic parameters substituted), and up to 3 relevant candidate failure reasons (arity, effects, `var`/`sink`/parameter type mismatch, or return type mismatch).
- Forwarded `diagnostics` from `enterConceptMatch` in `compiler/sigmatch.nim` whenever `c.diagnosticsEnabled` or `sfExplain in concpt.sym.flags`, attaching collected lines to `c.diagnostics` only on failure.

## Verification

- `tests/concepts/tconcept_decl_diagnostics.nim`: verifies diagnostics for missing procs, missing `var`/`sink` modifiers, wrong return type, wrong arity, and missing `{.noSideEffect.}`.
- Full `concepts` Testament category passes with zero regressions.
