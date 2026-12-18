# Linear ownership analysis: open considerations

These points follow the six review fixes `cb613a851`..`f7987b5a0`.
None is a confirmed defect.
Each entry says what is known, what was not tested, and what a next step would be.
The analysis is `track` in `compiler/optimizer.nim`; the lowering is in `compiler/injectdestructors.nim`.

## Policy: Defects and specific handlers

Since [call Defects](linear-call-defects.md), every call whose callee lacks `sfNeverRaises` has a `Defect` exit.
A handler for specific catchable exceptions therefore never discharges a ticket after an ordinary call.

```nim
try: discard risky(cond)
except ValueError: discard
discard redeem(l)   # rejected
```

The alternative is to state the guarantee modulo Defects, treating a Defect as a program bug.
That would accept the code above and reject nothing on account of a Defect that only a callee can raise.
This is a decision about the feature's contract and has not been made explicitly; the current behaviour follows the review's recommendation.

Not checked: the behaviour under `--panics:on`.
Defects abort there, so every Defect exit would be a spurious rejection.

Recording Defect-free routines in the effect pass was tried and gives almost nothing.
`sempass2` sets `canRaiseDefect` for any routine that touches a type whose hooks lack `sfNeverRaises`, which includes every exception `ref`, so even `proc p(e: ref ValueError) = raise e` does not qualify.

## Temporaries have no slot

The analysis tracks named locals.
A ticket held by an argument temporary is invisible to it.

[Wrapped sink arguments](linear-wrapped-sink.md) works around this by letting the moved local stand in for the temporary whenever the sink parameter's type stores the ticket type by value.
Two consequences:

- `take(makeWrap(redeem(t)), 10 div d)` is rejected with a diagnostic that names `t`, although `t` was redeemed. The wrapper returned by `makeWrap` is what would be dropped.
- `take(hold(1), 10 div d)`, where no local is involved, is probably still accepted while the division can drop the wrapper. This was not tested.

A fix in the injector would cover both: evaluate a pending sink argument into a temporary when a later argument can raise, as `stageFields` does for constructor fields, and give that temporary the deferred check from [staged fields](linear-staged-field.md).
The type test in `owns` would then be unnecessary.
The `take(hold(1), 10 div d)` probe decides whether this is needed or only tidier.

## Generated sinks of case objects

[Case object sinks](linear-case-object-sink.md) defers the diagnostic in `genSink`.
The sink is marked unavailable in `fillBodyObj` (`compiler/liftdestructors.nim`) because it switches to the destructor path for the old branch.

- An assignment to a destination that is not a local symbol, such as `obj.h = hold(2)`, still takes the immediate path and reports `'=sink' is not available`. Not tested; the message is less useful than the `=destroy` one.
- If a generated sink were unavailable for another reason while the destructor is also unavailable, a rejected overwrite would report `=destroy` only.

## Duplicate-diagnostic suppression

`checkMoves` empties a rejected pre-overwrite destructor call so that staged field temporaries are not reported as well.
This depends on overwrite checks running before move checks over the same tree.
Passing the rejected call to the analysis as a node to skip would remove that ordering dependency and leave the tree unchanged.

## Evaluation order

[Assignment order](linear-assignment-order.md) makes the ownership analysis visit the destination first.

- `compiler/dfa.nim` still generates the value before the destination for the last-read analysis. The two passes disagree; `s[redeem(t)] = x` being rejected as "not the last read" is one visible effect.
- The executable regression asserts that `store(s, 0)` raises `DivByZeroDefect`. It does not observe that the ticket was redeemed before the division, so destination-first evaluation rests on `doc/manual.md` and `genAsgn`, not on a run.
- Discriminant assignments and the JS and VM backends were not examined.

## Coverage

- The new regressions are accept/reject checks. Few observe at run time that an accepted routine redeems its ticket on an exceptional path.
- `stageFields` changed for every type with an unavailable destructor. It is exercised by the `tlinear_*.nim` tests, the two-stage compiler build, and the `destructor`, `arc` and `exception` categories with `--valgrind:off`.
- JS-backend tests could not run on the development machine (no working `node`), and nothing ran under valgrind.
- [Loop overwrite](linear-loop-overwrite.md) (`cb613a851`) was not re-reviewed with the later fixes.

## Structure of the analysis

`builtinDefects` and `addRaises` enumerate what can raise; anything not listed is assumed not to.
Each of the six fixes was a place where that enumeration, or the assumed order or location of a value, differed from code generation.
A missed case is a silent leak.

Two changes would alter that:

- Invert the default. Treat an unrecognised node as able to raise and list the shapes known to be safe. A missed case then costs a spurious rejection.
- Add a differential harness. Generate small routines around a ticket type that counts redemptions, inject failures at each fallible point, and require that every accepted routine redeems exactly once on every exit. This tests accepted programs directly instead of relying on source review.
