from mcleancore_base_obj import BaseObj, BaseRef, NamedObj, GenBase

type
  SubObj* = object of BaseObj
    extra*: int
  GrandSubObj* = object of SubObj
    leaf*: int
  SubRef* = ref object of BaseRef
    extra*: int
  SubNamedObj* = object of BaseObj
    tag*: string
  SubNamedRef* = ref SubNamedObj
  GenSub*[T] = object of GenBase[T]
    extra*: int
  # Orphan alias in another module: nominal root is still `mcleancore_base_obj.NamedObj`!
  OrphanRef* = ref NamedObj

proc describe*(x: SubObj): string = "SubObj:" & $x.id & ":" & $x.extra
proc describe*(x: SubRef): string = "SubRef:" & $x.id & ":" & $x.extra
proc onlySubNamed*(x: SubNamedRef): string = "SubNamed:" & x.tag
# Must NOT attach because `OrphanRef` unwraps to `mcleancore_base_obj.NamedObj` (different owner!)
proc orphanOp*(x: OrphanRef): int = x.val + 999
