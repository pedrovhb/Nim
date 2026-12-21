type
  BaseObj* = object of RootObj
    id*: int
  BaseRef* = ref object of RootObj
    id*: int
  NamedObj* = object
    val*: int
  NamedHolder* = object
    inner*: NamedObj
  NamedRef* = ref NamedObj
  NamedPtr* = ptr NamedObj
  GenBase*[T] = object of RootObj
    item*: T
  GenNamedObj*[T] = object
    item*: T
  GenNamedRef*[T] = ref GenNamedObj[T]

proc describe*(x: BaseObj): string = "BaseObj:" & $x.id
proc describe*(x: BaseRef): string = "BaseRef:" & $x.id
proc onlyBase*(x: BaseObj): string = "onlyBase:" & $x.id
proc onlyBaseRef*(x: BaseRef): string = "onlyBaseRef:" & $x.id
proc borrowNamed*(h: NamedHolder): lent NamedObj = h.inner
proc borrowSelf*(x: NamedObj): lent NamedObj = x
proc readNamed*(x: NamedObj): int = x.val
proc readNamedRef*(x: NamedRef): int = x.val * 2
proc readNamedPtr*(x: NamedPtr): int = x.val * 3
proc readGenNamedRef*[T](x: GenNamedRef[T]): T = x.item
proc readGenBase*[T](x: GenBase[T]): T = x.item
