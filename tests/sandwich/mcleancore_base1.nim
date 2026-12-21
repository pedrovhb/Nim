import std/macros

type
  BaseMethObj* = ref object of RootObj

# Exactly ONE base overload of each routine in scope!
proc present*(ctx: int; x: int): string = "base-present:" & $ctx & ":" & $x
proc presentRev*(x: int; ctx: int): string = "base-presentRev:" & $x & ":" & $ctx
func fop*[C, T](ctx: C; x: T): string = "base-fop"

iterator myItems*(x: int): int =
  yield x

template myTmpl*(x: int): string =
  "base-tmpl:" & $x

macro myMac*(x: int): string =
  newLit("base-mac")

method myMeth*(x: BaseMethObj): string {.base.} =
  "base-meth"

# Generic procs seeing ONLY 1 overload and NO `mixin`!
proc callPrefix*[C, T](ctx: C; x: T): string =
  present(ctx, x)

proc callUfcsCtx*[C, T](ctx: C; x: T): string =
  ctx.present(x)

proc callUfcsItem*[T, C](x: T; ctx: C): string =
  x.presentRev(ctx)

proc callFallbackPrefix*[C, T](ctx: C; x: T): string =
  fop(ctx, x)

proc callFallbackUfcs*[C, T](ctx: C; x: T): string =
  ctx.fop(x)

proc callIterPrefix*[T](x: T): seq[int] =
  for v in myItems(x):
    result.add v

proc callIterUfcs*[T](x: T): seq[int] =
  for v in x.myItems():
    result.add v

proc callTmplPrefix*[T](x: T): string =
  myTmpl(x)

proc callTmplUfcs*[T](x: T): string =
  x.myTmpl()

proc callMacPrefix*[T](x: T): string =
  myMac(x)

proc callMacUfcs*[T](x: T): string =
  x.myMac()

proc callMethPrefix*[T](x: T): string =
  myMeth(x)

proc callMethUfcs*[T](x: T): string =
  x.myMeth()

# Strictly closed calls: explicit `bind` and module-qualified calls MUST NOT use typeBoundOps!
proc callBindFallbackPrefix*[C, T](ctx: C; x: T): string =
  bind fop
  fop(ctx, x)

proc callBindFallbackUfcs*[C, T](ctx: C; x: T): string =
  bind fop
  ctx.fop(x)

proc callBindStrictPrefix*[C, T](ctx: C; x: T): string =
  bind present
  present(ctx, x)

proc callBindStrictUfcs*[C, T](ctx: C; x: T): string =
  bind present
  ctx.present(x)

proc callQualFallbackPrefix*[C, T](ctx: C; x: T): string =
  mcleancore_base1.fop(ctx, x)

proc callQualStrictPrefix*[C, T](ctx: C; x: T): string =
  mcleancore_base1.present(ctx, x)

converter toArea*(x: string): int = x.len
proc callConvPrefix*[T](x: T): int = toArea(x)
proc callConvUfcs*[T](x: T): int = x.toArea()
