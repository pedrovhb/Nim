from mcleancore_base1 import BaseMethObj

type
  SubMethObj* = ref object of BaseMethObj
    k*: int

method myMeth*(x: SubMethObj): string =
  "sub-meth:" & $x.k
