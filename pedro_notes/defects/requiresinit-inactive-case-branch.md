# `{.requiresInit.}` on inactive branches of `case` objects

## Symptom

Constructing a `case` object (or generic wrapper such as `Res[T, E]` / `Opt[T]`) on an inactive branch whose sibling branch holds a `{.requiresInit.}` type with either a field default value or a nested `case` object failed with `The <T> type requires the following fields to be initialized: ...`:

```nim
type
  Lin {.requiresInit.} = object
    id: int
    tag: string = "x"
  Res[T, E] = object
    case ok: bool
    of true: val: T
    of false: err: E

let r = Res[Lin, string](ok: false, err: "failed") # previously errored on `val: Lin`
```

Similarly, a nested `case` inside an inactive outer branch spuriously recorded missing `{.requiresInit.}` fields from the inactive inner branch.

## Root Cause

In `compiler/semobjconstr.nim` (`semConstructFields`, `of nkRecCase:`), the branch-detection loop called `semConstructFields(c, innerRecords, constrCtx, flags)` on *every* branch before determining which branch was active. Visiting inactive branches triggered `defaultNodeField` (which calls `semExpr` on a synthetic partial constructor of the field type) and inner `collectMissingCaseFields` mutations on `constrCtx.missingFields`.

## Fix

- Added read-only `branchHasInitField` in `compiler/semobjconstr.nim` and skipped inactive branches in the `nkRecCase` branch-detection loop.
- Passed `flags + {efWantNoDefaults}` during the branch-detection pass so default synthesis runs once on the active branch.
- Deduplicated entries appended to `constrCtx.missingFields`.

## Verification

- `tests/objvariant/trequiresinit_inactive_branch.nim` (`c` and `js`, `--mm:arc` and `--mm:orc`, VM `const` oracle): verifies `Res[T, E]`, `Opt[T]`, `ResReq[T, E]`, nested `{.requiresInit.}` `case` objects, and nested `nkRecCase`.
- `tests/objvariant/trequiresinit_inactive_branch_neg.nim` (`nim check`): verifies active branches, nested active branches, and non-variant `{.requiresInit.}` fields remain strictly enforced.
