type
  WebBlock* = object
    tag*: string
  PlainCtx* = object
    id*: int

func ctxRender*(ctx: WebBlock; x: int): string =
  ctx.tag & ":" & $x
