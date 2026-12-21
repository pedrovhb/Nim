discard """
  action: "run"
"""

from mcleancore_types import WebBlock, PlainCtx
from mcleancore_matrix import Matrix, NonImpl
import mcleancore_concepts

# ZERO `present`, `label`, `ctxRender`, or `secretOp` overloads in scope!

# Component 1: Declaration concepts consult typeBoundOps
static:
  # 1. Ops attached to `m.potentialImplementation` (`Self` = Matrix)
  doAssert Matrix is PresentableFor[WebBlock]
  doAssert NonImpl isnot PresentableFor[WebBlock]
  doAssert Matrix isnot PresentableFor[PlainCtx]

  doAssert Matrix is WebPresentable
  doAssert NonImpl isnot WebPresentable

  doAssert Matrix is HasLabel
  doAssert NonImpl isnot HasLabel

  doAssert Matrix is Joinable
  doAssert NonImpl isnot Joinable

  doAssert Matrix is HasLabelAndPresent[WebBlock]
  doAssert NonImpl isnot HasLabelAndPresent[WebBlock]

  # 2. Ops attached to concept generic param (`C` = WebBlock) & explicit param (`WebBlock`)
  # even when `Self` (`int`) is a built-in with no nominal root!
  doAssert int is CtxRenderable[WebBlock]
  doAssert int isnot CtxRenderable[PlainCtx]
  doAssert string isnot CtxRenderable[WebBlock]
  doAssert int is WebRenderable
  doAssert string isnot WebRenderable

# Component 3: Concept-seeded typeBoundOps (prefix, UFCS, property UFCS, named args, mixin)
proc runAll(): seq[string] =
  let wb = WebBlock(tag: "div")
  let mat = Matrix(rows: 3, cols: 4)
  result.add showPrefix(wb, mat)
  result.add showUfcsCtx(wb, mat)
  result.add showGenericParam(wb, mat)
  result.add showGenericParamUfcs(wb, mat)
  result.add showWebPrefix(wb, mat)
  result.add showWebUfcs(wb, mat)
  result.add showLabelPrefix(mat)
  result.add showLabelUfcs(mat)
  result.add showLabelProp(mat)
  result.add showBoth(wb, mat)
  result.add showBothInline(wb, mat)
  result.add showBothWeb(wb, mat)
  result.add showParamShadow("shadowed", mat)
  result.add showNamedArgs(wb, mat)
  result.add showCtxRender(wb, 42)
  result.add showCtxRenderUfcs(wb, 42)
  result.add showMixinPrefix(wb, mat)
  result.add showMixinUfcs(wb, mat)
  result.add joinInfix(mat, mat)
  result.add joinPrefix(mat, mat)

const expected = @[
  "div:Matrix(3x4)",
  "div:Matrix(3x4)",
  "div:Matrix(3x4)",
  "div:Matrix(3x4)",
  "div:Matrix(3x4)",
  "div:Matrix(3x4)",
  "mat-3x4",
  "mat-3x4",
  "mat-3x4",
  "mat-3x4|div:Matrix(3x4)",
  "mat-3x4|div:Matrix(3x4)",
  "mat-3x4|div:Matrix(3x4)",
  "shadowed",
  "div:Matrix(3x4)",
  "div:42",
  "div:42",
  "div:Matrix(3x4)",
  "div:Matrix(3x4)",
  "3x4@@3x4",
  "3x4@@3x4",
]

# Verify in VM (`const`) and at runtime
const vmRes = runAll()
doAssert vmRes == expected
doAssert runAll() == expected

# Negative checks & strict UFCS / prefix parity
static:
  # Typo inside a concept-constrained generic fails immediately at generic definition time!
  doAssert not compiles(block:
    proc badTypo[C](ctx: C; x: PresentableFor[C]): string =
      presnt(ctx, x)
  )

  # Undeclared prefix call outside concept/mixin fails at generic definition time
  doAssert not compiles(block:
    proc unguardedPrefix[C, T](ctx: C; x: T): string =
      secretOp(ctx, x)
  )

  # Undeclared UFCS call outside concept/mixin ALSO fails (strict UFCS/prefix parity!)
  doAssert not compiles(block:
    let wb = WebBlock(tag: "div")
    let mat = Matrix(rows: 2, cols: 2)
    discard unguardedUfcs(wb, mat)
  )

  # Concept-constrained generic calling a non-concept op fails for BOTH prefix and UFCS
  doAssert not compiles(block:
    proc conceptForeignPrefix[C](ctx: C; x: PresentableFor[C]): string =
      secretOp(ctx, x)
  )
  doAssert not compiles(block:
    let wb = WebBlock(tag: "div")
    let mat = Matrix(rows: 2, cols: 2)
    discard conceptForeignUfcs(wb, mat)
  )

  # Non-concept direct calls with 0 overloads in scope fail for BOTH prefix and UFCS
  doAssert not compiles(block:
    let wb = WebBlock(tag: "div")
    let mat = Matrix(rows: 2, cols: 2)
    discard present(wb, mat)
  )
  doAssert not compiles(block:
    let wb = WebBlock(tag: "div")
    let mat = Matrix(rows: 2, cols: 2)
    discard wb.present(mat)
  )

  # Non-implementing type rejected by concept constraint
  doAssert not compiles(block:
    let wb = WebBlock(tag: "div")
    let ni = NonImpl(v: 1)
    discard showPrefix(wb, ni)
  )
