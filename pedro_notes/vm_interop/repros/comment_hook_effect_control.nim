## The concrete comment accessors satisfy GC-safety; the exported indirect
## hook types in astdef do not currently preserve that effect information.
import compiler/ast

proc readComment*(node: PNode): string {.nimcall, gcsafe.} =
  node.comment

proc writeComment*(node: PNode; text: string) {.nimcall, gcsafe.} =
  node.comment = text
