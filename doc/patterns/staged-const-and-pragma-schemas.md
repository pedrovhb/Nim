# Staged `const` Reflection and Pragma Schemas

## When to Reach for This

Reach for this pattern when building serializers, validators, CLI/config parsers,
or UI/schema generators driven by **custom field/type pragmas** and compile-time
type introspection (`fieldPairs`, `hasCustomPragma`, `getCustomPragmaVal`,
`compiles(...)`), and you want:

- Clean separation between domain types and consumer code—without polluting
  every caller's namespace with short pragma identifiers like `unit`, `range`,
  or `label`.
- Zero-cost runtime execution via a **per-type `const` schema descriptor**
  validated at compile time (invalid pragma combinations fail the build rather
  than failing in production).
- Safe `compiles(...)` capability checks that never poison later type checks.

## The Naive Trap

Three sharp pitfalls hit pragma-driven reflection libraries in Nim:

1. **Re-exporting short pragma names from the library facade causes symbol
   collisions.** Short names like `range`, `unit`, `label`, or `role` collide
   with `system.range` or consumer local variables:

   ```nim
   # trap_pragma_collision.nim (must fail with "ambiguous identifier: 'range'")
   import std/macros
   template range*(lo, hi: float) {.pragma.}
   type Metric = object
     latency {.range(0.0, 500.0).}: float

   var m: Metric
   for _, fld in fieldPairs(m):
     when hasCustomPragma(fld, range): # collides with system.range!
       discard getCustomPragmaVal(fld, range)
   ```

2. **Older `compiles(...)` checks poisoned `typeInstCache` on failing generics.**
   When probing whether a generic wrapper or derived schema compiles for field
   type `F`, failed speculative instantiations inside `compiles(...)` could stay
   cached and make a *second* `compiles(...)` check return `true` erroneously.
   (Fixed on this fork in `6b9ed8d`; see
   [`../../pedro_notes/defects/compiles-type-cache.md`](../../pedro_notes/defects/compiles-type-cache.md).)
3. **Walking pragmas dynamically on every call wastes work and delays schema
   errors.** Re-inspecting and validating pragma bounds inside runtime hot paths
   both adds boilerplate and defers static schema mistakes (`lo > hi`) to runtime.

## The Pattern

Isolate pragma templates in a dedicated **`schema_pragmas`** submodule (imported
only by modules that declare annotated domain types—never re-exported by the
consumer entry point), pair single- and grouped multi-arg pragmas with a
`static:` / `const` **schema compiler** `buildSchema[T]()`, and use
`compiles(...)` feature probes safely when building the descriptor:

```nim
# schema_pragmas.nim
## Import ONLY in domain-model modules; do not re-export from consumer facades.
template fieldUnit*(u: string) {.pragma.}
template fieldBounds*(lo, hi: float) {.pragma.}
template redact*() {.pragma.}
```

```nim
# schema_core.nim
import std/macros
import schema_pragmas

type
  FieldSpec* = object
    name*: string
    unit*: string
    hasBounds*: bool
    lo*: float
    hi*: float
    redacted*: bool
    supportsText*: bool

  SchemaSpec* = object
    typeName*: string
    fields*: seq[FieldSpec]

func buildSchema*[T](): SchemaSpec {.compileTime.} =
  ## Compiles field pragmas and `compiles` capability probes into plain data.
  result = SchemaSpec(typeName: $T)
  var probe: T
  for fname, fval in fieldPairs(probe):
    var spec = FieldSpec(
      name: fname,
      supportsText: compiles($fval),
    )
    when hasCustomPragma(fval, schema_pragmas.fieldUnit):
      spec.unit = getCustomPragmaVal(fval, schema_pragmas.fieldUnit)
    when hasCustomPragma(fval, schema_pragmas.fieldBounds):
      let (loVal, hiVal) = getCustomPragmaVal(fval, schema_pragmas.fieldBounds)
      doAssert loVal < hiVal, "fieldBounds requires lo < hi"
      spec.hasBounds = true
      spec.lo = loVal
      spec.hi = hiVal
    when hasCustomPragma(fval, schema_pragmas.redact):
      spec.redacted = true
    result.fields.add(spec)

func formatSummary*[T](x: T; schema: static SchemaSpec): string =
  ## Runtime engine consumes the pre-staged `const` SchemaSpec with zero AST work.
  var i = 0
  for fname, fval in fieldPairs(x):
    let spec = schema.fields[i]
    inc i
    if result.len > 0: result.add("; ")
    if spec.redacted:
      result.add(fname & "=<redacted>")
    else:
      var valStr = if spec.supportsText: (when compiles($fval): $fval else: "<opaque>") else: "<opaque>"
      if spec.unit.len > 0:
        valStr.add(" " & spec.unit)
      when fval is SomeNumber:
        if spec.hasBounds and (float(fval) < spec.lo or float(fval) > spec.hi):
          valStr.add(" [out-of-bounds]")
      result.add(fname & "=" & valStr)
```

Domain modules import `schema_pragmas` to annotate plain data types; consumers
import `schema_core` and the domain type without importing `schema_pragmas`,
stage `const` schemas once, and execute identically on C, VM, and JS:

```nim
# schema_domain.nim
import schema_pragmas

type
  EndpointMetric* = object
    latencyMs* {.fieldUnit("ms"), fieldBounds(0.0, 5000.0).}: float
    apiKey* {.redact.}: string
    region*: string
```

```nim
# schema_main.nim
import schema_core
from schema_domain import EndpointMetric

const EndpointSchema = buildSchema[EndpointMetric]()

proc run(): string =
  let m = EndpointMetric(latencyMs: 12.5, apiKey: "sk-live-123", region: "us")
  formatSummary(m, EndpointSchema)

const vmOut = run()
let rtOut = run()
doAssert vmOut == rtOut
doAssert rtOut == "latencyMs=12.5 ms; apiKey=<redacted>; region=us"
```

## Why It Works & Key Invariants

- **Pragma isolation preserves caller hygiene.** Keeping `schema_pragmas` out of
  public facade exports lets callers write `let unit = ...`, `let range = ...`,
  or `let redact = ...` freely, while `schema_core` qualifies pragma symbols
  unambiguously (`schema_pragmas.fieldBounds`).
- **Grouped multi-argument pragmas bind as tuples.** On this fork (`f49cb758d`,
  see
  [`../../pedro_notes/defects/custom-pragma-grouped-params.md`](../../pedro_notes/defects/custom-pragma-grouped-params.md)),
  `getCustomPragmaVal(fval, schema_pragmas.fieldBounds)` reliably unpacks all
  grouped arguments `(loVal, hiVal)` rather than truncating to the first value.
- **Speculative `compiles(...)` probes stay clean.** Failed generic type or
  overload probes inside `compiles(...)` roll back `typeInstCache` / `procInstCache`
  deterministically (see
  [`../../pedro_notes/defects/compiles-type-cache.md`](../../pedro_notes/defects/compiles-type-cache.md)
  and
  [`../../pedro_notes/defects/compiles-proc-cache.md`](../../pedro_notes/defects/compiles-proc-cache.md)),
  preventing false positives across repeated field checks.
- **Single-pass `const` staging.** Evaluating `buildSchema[T]()` into a `const`
  or `static` descriptor eliminates runtime pragma metadata checks and enforces
  schema invariants (`loVal < hiVal`) during compilation.

## Pitfalls & When Not to Use It

- **Keep `var probe: T` valid for `{.requiresInit.}` types.** `var probe: T`
  fails inside `buildSchema[T]()` if `T` (or a nested field) carries
  `{.requiresInit.}`. For `{.requiresInit.}` records, inspect type fields via a
  macro (`getTypeImpl(T)`) instead of instantiating `var probe: T`.
- **Use `doAssert` (not `{.error.}`) inside `{.compileTime.}` value checks.** Inside `buildSchema`, `if loVal >= hiVal: {.error: ...}`
  triggers `{.error.}` whenever that branch is *semantically* reachable unless
  guarded by a compile-time `static:` / `when` check (`when` vs. `if`). In Nim,
  pragmas like `{.error.}` inside runtime `if` inside `{.compileTime.}` proc
  may fire unconditionally during semantic analysis—always guard `{.error.}` with
  `when` or raise a `Defect` / `doAssert` inside `{.compileTime.}`!
- **Qualify pragmas when short names match `system` identifiers.** Even in
  `schema_core`, avoid `hasCustomPragma(fld, range)` without module
  qualification; prefixing `schema_pragmas.` or using a domain prefix
  (`fieldBounds`) prevents shadowing.
- **When not to use it:** If field behavior varies per concrete type rather than
  per field annotation, prefer
  [Open Dispatch and Dual-Generic Fallbacks](open-dispatch-and-fallbacks.md).
