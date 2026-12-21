discard """
  action: "run"
"""

from mcleancore_types import WebBlock
from mcleancore_matrix import Matrix
from mcleancore_methsub import SubMethObj
import mcleancore_base1

# Caller-scope overload NOT attached to any nominal type (must NEVER leak into mcleancore_base1!)
func fop(ctx: int; x: float): string = "caller-scope-leaked"

proc runGenericChecks(): seq[string] =
  let wb = WebBlock(tag: "p")
  let mat = Matrix(rows: 2, cols: 5)
  result.add callPrefix(wb, mat)
  result.add callUfcsCtx(wb, mat)
  result.add callUfcsItem(mat, wb)
  result.add callFallbackPrefix(wb, mat)
  result.add callFallbackUfcs(wb, mat)
  result.add $callIterPrefix(mat)
  result.add $callIterUfcs(mat)
  result.add callTmplPrefix(mat)
  result.add callTmplUfcs(mat)
  result.add callMacPrefix(mat)
  result.add callMacUfcs(mat)
  result.add $callConvPrefix(mat)
  result.add $callConvUfcs(mat)
  # Explicit `bind` and qualified calls stay strictly closed (base fallback, NOT typeBoundOps)
  result.add callBindFallbackPrefix(wb, mat)
  result.add callBindFallbackUfcs(wb, mat)
  result.add callQualFallbackPrefix(wb, mat)
  # Zero caller-scope leakage for non-nominal types (int, float)
  result.add callFallbackPrefix(1, 2.5)
  result.add callFallbackUfcs(1, 2.5)
  # Base overload still works for ints
  result.add callPrefix(7, 8)
  result.add callUfcsCtx(7, 8)

const expected = @[
  "p:Matrix(2x5)",
  "p:Matrix(2x5)",
  "rev:p:2x5",
  "tbo-fop:p:2",
  "tbo-fop:p:2",
  "@[2, 5]",
  "@[2, 5]",
  "tbo-tmpl:2",
  "tbo-tmpl:2",
  "tbo-mac",
  "tbo-mac",
  "10",
  "10",
  "base-fop",
  "base-fop",
  "base-fop",
  "base-fop",
  "base-fop",
  "base-present:7:8",
  "base-present:7:8",
]

const vmRes = runGenericChecks()
doAssert vmRes == expected
doAssert runGenericChecks() == expected

# Method interaction (runtime dynamic dispatch)
let sm = SubMethObj(k: 9)
doAssert callMethPrefix(sm) == "sub-meth:9"
doAssert callMethUfcs(sm) == "sub-meth:9"

# Closed `bind` and qualified calls must reject type-bound ops when base doesn't match
static:
  doAssert not compiles(block:
    let wb = WebBlock(tag: "p")
    let mat = Matrix(rows: 2, cols: 5)
    discard callBindStrictPrefix(wb, mat)
  )
  doAssert not compiles(block:
    let wb = WebBlock(tag: "p")
    let mat = Matrix(rows: 2, cols: 5)
    discard callBindStrictUfcs(wb, mat)
  )
  doAssert not compiles(block:
    let wb = WebBlock(tag: "p")
    let mat = Matrix(rows: 2, cols: 5)
    discard callQualStrictPrefix(wb, mat)
  )
