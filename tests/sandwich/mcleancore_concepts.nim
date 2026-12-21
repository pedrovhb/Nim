from mcleancore_types import WebBlock

type
  PresentableFor*[C] = concept
    func present(ctx: C; x: Self): string

  WebPresentable* = concept
    func present(ctx: WebBlock; x: Self): string

  HasLabel* = concept
    func label(x: Self): string

  HasLabelAndPresent*[C] = HasLabel and PresentableFor[C]

  CtxRenderable*[C] = concept
    func ctxRender(ctx: C; x: Self): string

  WebRenderable* = concept
    func ctxRender(ctx: WebBlock; x: Self): string

  Joinable* = concept
    func `@@`(a, b: Self): string

# Notice: ZERO `present`, `label`, or `ctxRender` overloads are in scope here!
proc showPrefix*[C](ctx: C; x: PresentableFor[C]): string =
  present(ctx, x)

proc showUfcsCtx*[C](ctx: C; x: PresentableFor[C]): string =
  ctx.present(x)

proc showGenericParam*[C; T: PresentableFor[C]](ctx: C; x: T): string =
  present(ctx, x)

proc showGenericParamUfcs*[C; T: PresentableFor[C]](ctx: C; x: T): string =
  ctx.present(x)

proc showWebPrefix*(ctx: WebBlock; x: WebPresentable): string =
  present(ctx, x)

proc showWebUfcs*(ctx: WebBlock; x: WebPresentable): string =
  ctx.present(x)

proc showLabelPrefix*(x: HasLabel): string =
  label(x)

proc showLabelUfcs*(x: HasLabel): string =
  x.label()

proc showLabelProp*(x: HasLabel): string =
  x.label

proc showBoth*[C; T: HasLabelAndPresent[C]](ctx: C; x: T): string =
  label(x) & "|" & ctx.present(x)

proc showBothInline*[C](ctx: C; x: HasLabel and PresentableFor[C]): string =
  label(x) & "|" & ctx.present(x)

proc showBothWeb*(ctx: WebBlock; x: HasLabel and WebPresentable): string =
  label(x) & "|" & ctx.present(x)

proc showParamShadow*(label: string; x: HasLabel): string =
  # Local parameter named `label` must shadow concept op name `label`
  label

proc showNamedArgs*[C](ctx: C; x: PresentableFor[C]): string =
  present(ctx = ctx, x = x)

proc showCtxRender*[C](ctx: C; x: CtxRenderable[C]): string =
  ctxRender(ctx, x)

proc showCtxRenderUfcs*[C](ctx: C; x: CtxRenderable[C]): string =
  ctx.ctxRender(x)

proc showMixinPrefix*[C, T](ctx: C; x: T): string =
  mixin present
  present(ctx, x)

proc showMixinUfcs*[C, T](ctx: C; x: T): string =
  mixin present
  ctx.present(x)

# Non-concept generic: UFCS undeclared op must NOT trigger typeBoundOps
proc unguardedUfcs*[C, T](ctx: C; x: T): string =
  ctx.secretOp(x)

# Concept-constrained generic calling an op NOT declared in the concept via UFCS
proc conceptForeignUfcs*[C](ctx: C; x: PresentableFor[C]): string =
  ctx.secretOp(x)

proc joinInfix*(a, b: Joinable): string =
  a @@ b

proc joinPrefix*(a, b: Joinable): string =
  `@@`(a, b)
