# Owned VM expression results survive materialization

## Symptom and reproducer

The exported `vm.evalExpr` returns an AST value copied from VM storage. Repeated
evaluation of a procedure returning a managed string or sequence nevertheless
retains the source payload in the VM heap after its top-level frame is removed.

`tests/compilerapi/tvmexpressionresult.nim` loads ordinary runtime source with
`nimeval`, constructs an already typed zero-argument call to a known routine,
and exercises the existing `evalExpr` entry point. It does not depend on the new
semantic expression API. The routines return a 65,527-byte string and a sequence
containing two such strings.

At the maintained source baseline `557100b14`, the first repeated pair retains
196,688 VM payload bytes. The expected behavior is stable VM payload usage and
stack position after each materialized result, with the returned host value
remaining valid after interpreter disposal.

## Cause and repair

`genExpr` deliberately preserves its `:vmres` temporary for the caller. The
top-level `execute` helper converts that value with `regToNode` and pops the
frame, but does not destroy the owned value. Popping frame storage alone does
not release nested string or sequence payloads.

Release the result with `destroyReg` in a `defer` around `regToNode`, before the
frame is popped. This also covers an exception during host materialization.
Match `evalConstExprAux`: typedesc values and the legacy `nimVmNoInject` path
must not be destroyed as ordinary managed result storage.

## Validation and limits

The focused regression checks eight repeated string/sequence pairs, stack and
VM payload stability, explicit disposal, and a retained host string after
disposal. Its matrix covers ORC and refc hosts. Validation commands and outputs
are retained in the runtime lab's embedding-repairs results.

This change does not claim to unwind interpreted locals when execution fails
before `rawExecute` returns a result address. It does not reclaim accumulated
VM bytecode or change the existing identity restrictions of materialized
reference/closure values.
