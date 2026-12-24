# Distinguish structural reads from arbitrary implementation access

## Symptom

In `c948a9c0e63c187420e06ab5d7c7502036ced909`, editing a private runtime helper in a module with a public template rechecked importers that expanded only the template.
The compiler's own `msgs.nim` provides a large example.
Changing a private column test from `col > 0` to `col >= 1` reran 65 module checks for one changed semantic module.
The caller sees the same declarations, template definitions and type identities.

## Reproducer and invariant

[The regression](../../tests/compiler/ticstructuralreads.nim) imports a producer with a template, a public procedure and a private helper.
It checks runtime output and uses a compile-time message to distinguish a reused consumer from a rechecked one.
Changing only the private helper should update runtime output without rechecking the consumer.
Changing the template must recheck it.
Once that same importer folds the public call into a constant, a change to its private callee must also recheck it.

## Cause and design

The old scheduler chose one of two fingerprints for every dependency.
The public interface excludes all routine bodies and does not expose the identity of a generic type instantiated by an importing module.
Consequently even template expansions and type-cache hits requested the entire implementation, including unrelated private routines.

The new structural fingerprint retains template bodies, exact type and symbol definitions, offers, replay metadata and the transitive public interface.
It omits expressions in eligible private, non-generic module-level procedures and functions.
The serializer keeps nested declarations and type definitions even in an omitted range, since an offered type may be defined at its first use inside a private body.
Content-named copies of numeric literal types have a second source of noise.
Changing a literal can move the first definition from that private body into an observed declaration.
For these copies, the fingerprint uses the digest of the full definition at every visible reference, including the definition site.
An embedded second declaration disqualifies a copy from this normalization.
VM calls, `getImpl`, generic routine instantiation and hidden imports keep the original full dependency.
If one member of an import cycle makes a stronger request, that request governs the entire group.
The IC format change excludes snapshots produced before structural edge recording.

## Validation and scope

The new regression failed on stock IC when the private edit reran the consumer's `static` message.
`mise run build` produced identical release stages and passed the smoke test.
Testament passed `ticstructuralreads`, `tmeta_smoke`, `tmeta_transitive`, `tmeta_generic`, `ttransitiveoffer`, `timporthidden`, `tgeneric_offer_body_edit`, `tinline_body_edit` and `tstaticreadrebuild`.
On the 40-module layered benchmark, the changed leaf updated one semantic run marker instead of five.
Inserting an earlier private type and procedure still invalidated the importer chain.
Each edited program and its restored source produced the same result as a fresh classic build.

Runtime readers still depend on the existing lowering and code-generation body dependencies.
The change does not make overlapping module mutations or process-external compile-time effects safe.
