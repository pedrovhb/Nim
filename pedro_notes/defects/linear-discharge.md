# An unavailable destructor rejects a fully consumed value

## Reproduction

```nim
type LinearTicket = object
  id: int

proc `=copy`(dst: var LinearTicket, src: LinearTicket) {.error: "LinearTicket cannot be copied".}
proc `=destroy`(x: LinearTicket) {.error: "LinearTicket must be redeemed".}

proc redeem(t: sink LinearTicket): int =
  result = t.id
  wasMoved(t)

proc main() =
  var l = LinearTicket(id: 99)
  echo "redeemed: ", redeem(l)

main()
```

On Linux x86-64 the fork releases `b889c9d3b` (2.4.3) and `51aa15799` (2.4.5) both rejected the local `l` in `nim c`.
`nim check` also rejected the sink parameter `t`.
Both reported the custom `=destroy` error.
These are observations of the fork releases.

The program should pass `nim check` and print `redeemed: 99` under `nim c -r`.
An unused ticket or a path that leaves it live must still report the destructor error.
Passing the same ticket to `redeem` twice requires a copy on the first call and must report the custom copy error.

## Cause and repair

`compiler/injectdestructors.nim` used to diagnose the unavailable destructor as soon as it registered cleanup.
For a local this happened before the compiler had even lowered its initializer and subsequent uses.
The existing optimization that cancels adjacent move resets and destructors cannot establish the required property.
For example, `echo` can raise after `redeem` has already taken the ticket.
Cleanup of the string used by `echo` must survive.

For a scope-owned location with an unavailable destructor, injection now checks the lowered body before assembling its finalizers.
`compiler/optimizer.nim` starts a sink parameter live and tracks a local from initialization.
A whole-location move or its `wasMoved` hook clears the obligation.
A write can create a new obligation.
The check follows the compiler's actual move decisions, so copying an argument or resetting one field cannot discharge the whole location.
It keeps the reset operation and omits the unavailable cleanup only when no live value reaches an exit.

The analysis joins branches, follows loop back edges, and keeps returns, breaks and exceptions separate from fallthrough.
It applies `finally` to each pending exit.
An exception while evaluating a later argument can prevent transfer to the callee, whereas an exception from the callee itself happens after transfer.
Compiler exception effects and handler types determine which exceptional paths can continue.

`compiler/semexprs.nim` checks sink parameters even when a probed routine never mentions them in its body.
A `compiles` expression within a routine checks its own locals without prematurely finalizing the enclosing routine's parameters.

## Validation

Use a compiler built from the corrected source and its matching library.

```sh
nim check --hints:off tests/destructor/tlinear_discharge.nim
nim c -r --hints:off tests/destructor/tlinear_discharge.nim
nim check --hints:off tests/destructor/tlinear_leaks.nim
nim c --errorMax:0 --hints:off tests/destructor/tlinear_leaks.nim
```

The last two commands should fail.
Testament checks the custom messages and source locations in both modes.
The positive regression includes successful and rejected `compiles` expressions.
It runs both branches of a discharge and checks the result of discharging in `finally` during return and exception propagation.

Two direct release stages from `51aa15799` with the correction produced identical compiler binaries.
The original example passed `nim check`, `nim c -r` and `nim e`.
`--expandArc:main --expandArc:redeem` showed only the string temporary's cleanup in `main` and no ticket cleanup in either routine.
The native regression passed under ARC and ORC with C and C++ using `goto` and `setjmp`, and with C++ native exceptions.
It also passed with C and refc.

Testament passed 628 cases across `arc`, `destructor`, `compiles`, `exception`, `init`, `alias`, `closure` and `generics`.
Three `texceptions2` configurations and `texplicit_dummy_closure` were skipped.
The existing `tests/errmsgs/t24996.nim` rejection passed separately.
`nix build --no-link .#default .#nimble` passed the package checks.

## Limits

This check concerns ownership at scope exit.
Overwriting an existing value, abandoning a temporary and destroying a global retain their own hook checks.
An explicitly exposed address can permit writes through aliases, so this analysis conservatively retains the obligation.
It relies on the compiler's available call effects and trusts explicit `move` and `wasMoved` operations.
It does not enforce a general prohibition on reading a moved-from slot.

Direct `wasMoved(x)` and `` `=wasMoved`(x) `` are intentional escape hatches, including from a module other than the type's definition.
The compiler treats them as an explicit discharge without calling `=destroy` or `redeem`.
Consequently, `{.error.}` on `=destroy` prevents accidental drops but cannot enforce `redeem` as the only way to consume a value.
Code that requires `redeem` for an external obligation must keep that obligation in an API or runtime protocol rather than relying solely on the destructor pragma.
`tests/destructor/tlinear_public_escape.nim` records this cross-module contract for both calls and verifies that an ordinary undisposed value still fails `compiles`.
