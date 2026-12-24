# IDE occurrences invalidated structural IC readers

## Reproducer

In `718eef1df`, a private helper changing from one template call to another could still recheck unrelated importers.
The [regression](../../tests/compiler/ticexpansionindex.nim) expects a caller that expands a separate, unchanged template to reuse its semantic result while the executable changes from 11 to 12.
The previous compiler reran that caller's compile-time message.
Changing `col > 0` to `col >= 1` in the compiler's private `toMsgLocationImpl` had the same effect across 65 module checks.

## Cause and change

The writer places `(expansion <symbol>)` occurrences in the top-level module metadata, outside the body of the routine containing the expansion.
`processTopLevel` skips `ttExpansion` when loading a module.
`nim track` instead scans the original binary NIF for occurrences with source positions.

Exclude only the one-symbol top-level expansion record from the structural fingerprint.
Keep the record in the semantic artifact and full implementation fingerprint.
The actual template, expanded declarations, nested definitions and VM body dependencies retain their existing treatment.

## Validation and limits

A release ORC build passed `ticexpansionindex` and `ticstructuralreads`.
The new test verifies execution, the absence of an unnecessary semantic pass, updated definition and usage queries, and invalidation when the consumer also evaluates the private implementation through the VM.
A separate `getImpl` probe saw both changes and restoration through a template returning the private symbol.
This change leaves backend work driven by updated semantic artifacts and the existing body-dependency rules.
