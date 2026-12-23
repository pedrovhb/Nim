# Linear ownership analysis: open considerations

These points follow the six review fixes `cb613a851`..`f7987b5a0`.
None is a confirmed defect.
Each entry says what is known, what was not tested, and what a next step would be.
The analysis is `track` in `compiler/optimizer.nim`; the lowering is in `compiler/injectdestructors.nim`.

## Policy: Defects and specific handlers (settled: modulo Defects)

Linear discharge is now explicitly defined **modulo `Defect`**, matching Nim's `raises` effect system:

- Normal control flow (`fallthrough`, `return`, `break`, overwrites, composites) and catchable / declared / unknown exception exits (`canRaise` / `effects[exceptionEffects]`) are strictly tracked and must discharge every live linear value.
- `builtinDefects` and synthetic `Defect` call exits have been retired from `compiler/optimizer.nim`. Uncaught `Defect` exits at scope exit are ignored, while an explicit `raise SomeDefect` caught locally by `except Defect:` still flows into the handler so forgetting to discharge before returning from that handler is caught.
- `{.raises: [].}` calls, indirect `{.raises: [].}` callbacks, checked expressions, `doAssert`, and `try: risky() except ValueError:` all discharge cleanly, and `--panics:on` produces no spurious rejections.
- `findLeak` now attaches an exit-site witness (`LeakWitness`) to non-fallthrough `=destroy` diagnostics so early `return`, `break`, and unhandled-exception leaks report the offending statement or callee directly.
- Retiring `builtinDefects` also resolved a `nim js` compiler crash (`invalid kind for lastOrd(tyString)`) when mutating a `var seq[string]` alongside a live linear `sink` parameter.

## Temporaries have no slot (resolved by sink argument staging)

Resolved in [pending sink argument unwind staging](sink-arg-exception-unwind.md): `compiler/injectdestructors.nim` now stages pending `sink` arguments (and sink-passed constructors) before later raising arguments via `addLocalDestroy`, and `pendingSink` / `owns` have been removed from `compiler/optimizer.nim`. Both temporary and composite `sink` arguments before catchable raises are now tracked on their staged temporary directly (while `10 div d` is permitted under the modulo-`Defect` policy).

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
