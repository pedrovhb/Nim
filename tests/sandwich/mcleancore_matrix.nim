from mcleancore_types import WebBlock

type
  Matrix* = object
    rows*, cols*: int
  NonImpl* = object
    v*: int

func present*(ctx: WebBlock; x: Matrix): string =
  ctx.tag & ":Matrix(" & $x.rows & "x" & $x.cols & ")"

func presentRev*(x: Matrix; ctx: WebBlock): string =
  "rev:" & ctx.tag & ":" & $x.rows & "x" & $x.cols

func label*(x: Matrix): string =
  "mat-" & $x.rows & "x" & $x.cols

func fop*(ctx: WebBlock; x: Matrix): string =
  "tbo-fop:" & ctx.tag & ":" & $x.rows

iterator myItems*(x: Matrix): int =
  yield x.rows
  yield x.cols

template myTmpl*(x: Matrix): string =
  "tbo-tmpl:" & $x.rows

import std/macros
macro myMac*(x: Matrix): string =
  newLit("tbo-mac")

proc secretOp*(ctx: WebBlock; x: Matrix): string =
  "secret:" & ctx.tag & ":" & $x.rows

converter toArea*(x: Matrix): int = x.rows * x.cols

func `@@`*(a, b: Matrix): string = $a.rows & "x" & $a.cols & "@@" & $b.rows & "x" & $b.cols
