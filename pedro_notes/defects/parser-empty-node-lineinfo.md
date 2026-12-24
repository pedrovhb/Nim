# `parseIdentColonEquals` stamps empty `nkIdentDefs` slots with lookahead `TLineInfo`

## Symptom and expected behavior

In `compiler/parser.nim`, `parseIdentColonEquals` used `newNodeP(nkEmpty, p)`
for omitted type annotations and omitted default values in `nkIdentDefs` nodes
(variable declarations, routine parameters, object fields, and tuple fields).
Because `newNodeP` captures `parLineInfo(p)` from the current lookahead token
(such as `,`, `)`, or the first token of the following line), those `nkEmpty`
placeholders carried non-`unknownLineInfo` source positions belonging to
unrelated subsequent tokens.

Every other empty placeholder site in `compiler/parser.nim` uses `p.emptyNode`,
whose `info` is `unknownLineInfo`. Empty `nkIdentDefs` slots should match that
invariant so AST walkers and span-computation passes do not mistake a lookahead
delimiter or next-line token for part of the declaration.

## Source-level cause

Lines 1096 and 1104 of `compiler/parser.nim` in `parseIdentColonEquals` called
`result.add(newNodeP(nkEmpty, p))` instead of `result.add(p.emptyNode)`.

## Repair

Replaced both `newNodeP(nkEmpty, p)` calls in `parseIdentColonEquals` with
`p.emptyNode`.

## Validation

Added `tests/compilerapi/tparser_empty_lineinfo.nim`, which parses `var`, `let`,
`proc` parameter lists, object fields, and tuple fields with omitted type and
default slots and asserts that every `nkEmpty` node has `info == unknownLineInfo`.

Verified with:
```sh
/tmp/Nim/bin/nim c -r --mm:orc -d:nimcore -d:nimCompilerCycleTracking -d:nimCompilerOwnedComments --path:/tmp/Nim --nimcache:/tmp/nim_test_cache tests/compilerapi/tparser_empty_lineinfo.nim
```

## Remaining limitations

None for `nkIdentDefs`; other AST productions already use `p.emptyNode`.
