# Metadata retention investigation, 14 November 2026

## Outcome

The large residual native growth was traced to a general compiler ownership
error: explicit return expressions overwrote already-owned `result` values
without destroying their old contents. The independent correction is documented
in [return-result-overwrite.md](../../../defects/return-result-overwrite.md).

With the corrected native compiler, AST cycle tracking and final node-owned
comments enabled, the phase fixture reports 327,008 occupied bytes after its
first full lifetime and 332,944 after twelve. The fixture itself retains a JSON
sample after each measurement, accounting for roughly 528 bytes per sample.
These figures establish removal of the previous multi-megabyte growth; a fixed-
array, delayed-reporting integration fixture is used elsewhere for a genuine
longer-run plateau check.

## Phase isolation

All modes create a fresh interpreter, destroy it, return from the host helper,
and then run `GC_fullCollect`. The constructor already compiles the system
module. `empty` adds a discard script; `source` adds an exported 4,096-element
sequence and count procedure; `call` also invokes that procedure and checks 4096.

| Mode | Initial occupied bytes | Occupied bytes after 4 lifetimes |
| --- | ---: | ---: |
| Constructor only | 28,192 | 15,160,784 |
| Load discard script | 28,176 | 15,160,768 |
| Load sequence/procedure source | 28,176 | 15,171,440 |
| Load and call | 28,176 | 15,169,792 |

These baseline hosts enabled AST cycle tracking and used the existing process-
global comment storage. Nearly all growth already appeared before loading any
user source. Commands and source snapshots: [phases-orc.json](phases-orc.json).

`phases-owned-orc.json` is an explicitly intermediate control: a direct string
comment field placed before the discriminator enlarged TNode from 40 to 64 bytes.
It retained 47,946,576 occupied bytes after 12 call lifetimes. That obsolete layout
is useful allocation evidence but is not the final production representation.
The final nullable comment box adds 8 bytes per node, yielding sizeof(TNode)=48.

## Allocation profile and checkpoint

The malloc-backed diagnostic host used the intermediate 64-byte comment layout
and cycle tracking. Valgrind classified 17,903 direct bytes in 211 blocks and
3,774,028 indirect bytes in 51,070 blocks as lost after one constructor-only
lifetime. An in-process checkpoint immediately after the full collection,
before main/module cleanup, reproduced exactly those direct and indirect totals.
Live globals changed the possible/reachable totals only.

The 168 representative TNode direct allocations anchor 3,450,058 bytes of the
lost graphs. Six TSym allocations anchor 54,258 bytes; sequence backing storage
and 23 path strings account for the other direct roots. No direct-loss anchor
was a ModuleGraph, ConfigRef, or VM context. This alone does not establish a
cause: Valgrind chooses representatives within unreachable graphs.

Generated C then supplied the missing ownership explanation. For example,
`foldConStrStr` allocated its result node and returned nil on failed folding,
while `rawFindFile` returned a replacement path over its existing owned string.
Both emitted a raw result overwrite. A scoped five-payload reproducer confirmed
only 2 of 5 payloads destroyed under ARC/ORC, versus 5 of 5 under refc. Corrected
ARC/ORC destroys 5 of 5 and reduces the string-probe native delta from about697 KB
to 496 bytes.

- [Profiler command and source provenance](valgrind-constructor.json)
- [Allocation groups and checkpoint totals](allocation-summary.json)
- [Representative largest root stacks](valgrind-top-roots.txt)
- [In-process breakpoint/monitor command](valgrind-checkpoint.json)

The original 40 MB exit log and generated C are in the ignored
`.build/metadata-roots` directory. A 487 KB extract of all 110 definite-loss records
was also retained locally. No RSS figures are substituted for native allocator
occupied-memory measurements.

## Corrected phase measurement

[phases-return-fixed.json](phases-return-fixed.json) records constructor 4 and
call 12 with `nimCompilerCycleTracking`, `nimCompilerOwnedComments`, and
`nimOrcNoGen`. The no-generation flag isolates the independently repaired ORC
pruning issue; earlier paired default/no-generation hosts had identical bulk
retention. The compiler binary contains the return fix but not the subsequent
conditional-first-write or constructor-field-unwind corrections.

An initial build attempt using a binary directly beneath `.build/metadata-roots`
missed Nim's normal installation configuration. It is preserved as a failed
build receipt. The successful run used an isolated bin/config/lib layout and
explicit library path, with separate system and project configuration hashes.

## Independent defects discovered by regression expansion

The extended return cases exposed two further, separate issues. Conditional
initialization can leave a live value despite a later `nfFirstWrite` marker,
and in-place object-constructor assignment can lose staged owned fields when a
later field raises. Each also reproduces with ordinary assignment, independently
of the explicit-return shortcut. Their failed controls and later repairs are
kept separate from the return-only evidence.

`return_cases_extended.nim` and `return-result-extended-regressions.json` preserve
the wider diagnostic case set and its first failure. The committed focused
return test isolates the explicit-return defect and passes all four ARC/ORC ×
goto/setjmp combinations. `constructor_fields.nim` and its baseline receipt
isolate the constructor exception leak with an unchanged live destination.
