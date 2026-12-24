# Repeated signature traversal during destructor checking

## Symptom

`nim check` on `compiler/nim.nim` at `c948a9c0e63c187420e06ab5d7c7502036ced909` walked the generic type graph of an already queued routine 60,359 times.
On Linux x86-64 those walks took a median 1.76 seconds over five instrumented checks.
The cost grows with both the number of call sites and the size of each callee's parameter types.

## Reproduce

Run `bin/nim-local check --skipUserCfg --skipParentCfg --noNimblePath --mm:orc compiler/nim.nim` with an unmodified release compiler and the candidate.
The [focused regression](../../tests/destructor/tnimcheck_repeated.nim) reaches the same generic instantiation from multiple sites.
It must report the one invalid move in the instantiated body exactly once.
The diagnostic was correct before the optimization, but the compiler repeatedly traversed the same signature.

## Cause and change

`collectCheckRoutines` checked eligibility before consulting its set of enqueued IDs.
Eligibility calls `containsGenericType`, which follows types into fields and allocates its own traversal marker.
`canQueueRoutine` now rules out members of the existing set before walking the type graph.
Both collection paths add the ID only when they enqueue the routine.
An earlier reference outside the project can still be followed by an eligible definition.
There is no retained negative result, cross-request cache or change in the routine processing order.

## Validation

Two ORC release stages matched byte for byte.
The smoke tests and eight focused Testament cases passed.
On the C target with Valgrind disabled, `destructor` passed 153 cases with 15 skips and `compiles` passed eight cases.
Twelve direct ARC and ORC checks of six move-only and linear regressions matched reference status, stdout and stderr.

On a Ryzen 9 3900X, five interleaved `nim check` trials after warm-up went from a median 11,893 ms to 10,150 ms on the compiler.
The respective interquartile ranges were 124 and 154 ms.
A controlled type with 512 distinct array fields and 4,096 calls fell from 679 to 364 ms.
A one-field version and the small standard-library and layered application controls showed little change.
Timing is machine- and workload-dependent. The optimization is confined to the check-only destructor queue.
