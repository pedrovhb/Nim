# Generated destructors can lose a field's `{.error.}`

## Reproduction

Run this example with the [ticket fixture](../../tests/destructor/mlinear_ticket.nim) in scope.

```nim
type Pair = object
  a, b: LinearTicket

proc dropSecond() =
  var p = Pair(a: LinearTicket(id: 1), b: LinearTicket(id: 2))
  discard redeem(p.a)

dropSecond()
```

`LinearTicket` has unavailable `=copy` and `=destroy` hooks.
Moving `p.a` into `redeem` leaves `p.b` live.
Both `nim check` and `nim c` should reject the implicit destruction of `p` and report `LinearTicket must be redeemed`.
A `compiles` probe of the local statements should return `false`.

The Linux x86-64 fork release `c7333fa343be97188eeb120eedf16cfe8ba02bbb` accepted the program in both commands and returned `true` from a procedure-local probe.
The same happened independently for a single-field object, a tuple, a two-element array, a `ref object`, `std/options.some` and an active case-object branch.
The archive's `REVISION` matched the requested commit and the compiler used its bundled library.
These are results for the fork.

## Cause and repair

`compiler/liftdestructors.nim` emitted calls to unavailable destructors inside generated hooks without marking the outer destructor unavailable.
The [scope-exit check](linear-discharge.md) therefore saw an ordinary cleanup and never checked the aggregate's ownership.

When lifting a destructor, `destructorCall` propagates `sfError` and the first unavailable hook's error pragma.
This preserves the field's custom diagnostic through nested generated hooks.
The existing ownership check can still elide cleanup after a whole-value transfer.
A user-defined wrapper destructor can handle its fields directly.

Shared references need an additional check.
An upcast can erase the concrete type before the last reference drops, and `--mm:refc` can run the pointee destructor as a GC finalizer.
`compiler/sempass2.nim` checks the concrete pointee destructor when a reference is allocated by an object constructor or `new`.
It strips generic wrappers before lifting the pointee's hooks so that `refc` sees the same destructor as ARC and ORC.

## Validation

With the correction applied to fork revision `154b282a75f6b9dca1de8e50a2b84b9c19feb392`, the two-stage build, standard library smoke test and 16 Testament runs passed on Linux x86-64.

```sh
mise run build tests/destructor/tlinear_composites.nim \
  tests/destructor/tlinear_composite_leaks.nim tests/destructor/tlinear_ref_leaks.nim \
  tests/destructor/tlinear_discharge.nim tests/destructor/tlinear_leaks.nim \
  tests/destructor/turn_destroy_into_finalizer.nim tests/destructor/twasmoved_error.nim \
  tests/compiles/tcompiles_moveonly.nim
```

`bin/nim-local check` and `bin/nim-local c` separately rejected each of the seven examples with the ticket's message under ARC, ORC and refc.
Each isolated procedure-local `compiles` probe returned `false` in both commands under all three managers.
The regressions check source locations, `new`, an upcast to `RootRef` and generic reference allocation.
The positive controls run a whole-wrapper transfer and a custom destructor which redeems the ticket.

## Limits

Discharge tracks whole locations.
It does not prove separate consumption of every field or element, or specialize cleanup for an inactive case branch.
The reference check concerns ordinary allocation with the pointee destructor.
`new` with an explicit finalizer retains its own handling.
Custom cleanup and explicit resets retain their existing contracts.
