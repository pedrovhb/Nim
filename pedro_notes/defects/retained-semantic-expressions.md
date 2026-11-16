# Expression evaluation in a retained semantic context

## Problem

The compiler exposes `semWithPContext` for retained statement processing and
`vm.evalExpr` for already checked expressions, but there was no corresponding
public semantic expression operation. Treating a source call as a statement
rejects an unused return value; treating a host-selected symbol as a call skips
ordinary Nim overload resolution, generic instantiation, defaults, named
arguments and converters.

The runtime lab exposed the latter operation as a general Call control. Two
overloads `add(int)` and `add()` therefore made the name lookup fail before it
examined `[55]`, although the ordinary source expression `add(55)` was valid.
This was an embedding interface mismatch, not a defect in Nim's resolver.

## Change

Add `semExprWithPContext` next to the existing retained semantic APIs. It shares
their complete processing and diagnostic recovery, selecting expression
checking with `efWantValue`. System imports, pending routine bodies, compiler
lowering, effect tracking and vtable bookkeeping follow the same path. Automatic
interactive echo is omitted because the embedding host receives the value.
Normal compile-time evaluation during semantic analysis remains enabled.

The existing `vm.evalExpr` now deliberately accepts void expressions, handles an
empty generated program, and resets the VM work budgets for each entry. Its
input remains a semantically checked AST; the VM does not resolve source calls.
The independent result-ownership repair is documented in
`vm-expression-result-ownership.md`.

Hosts can now parse source, run the compiler's semantic expression operation,
restore the active VM module with `setupGlobalCtx`, and evaluate the checked
node. No host overload matcher, result global or generated wrapper is needed.
The retained context must remain open; `nimeval.evalScript` keeps its existing
whole-module reload contract.

## Regression and validation

`tests/compilerapi/tinterpreterexpressions.nim` exercises overloads (65 then 66),
generic instantiation, default and named arguments, an implicit converter,
varargs, void results, globals, strings and nested sequences. It checks stable
VM payload usage, stack position, global storage and private module symbol
count over 32 repeated evaluations. Separate expressions receive fresh loop
budgets. Copied values survive interpreter disposal. ORC and refc hosts pass.

The runtime lab adapter also passes the same compiler path with the complete
parsed statement-list AST, including a block expression and existing state.

## Limits

The compiler retains emitted bytecode, constants and generic specializations;
this change does not make a long-lived REPL bounded in total metadata. Procedure
code can be interleaved with expression code, so truncating the code buffer after
each call would invalidate cached procedure positions. There are no new
synthetic module declarations or result globals per evaluation.

Errors follow the existing semantic/VM contracts. The lab treats a failed
session as terminal and disposes it; this is not transactional rollback of
compile-time or runtime side effects.
