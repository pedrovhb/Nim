{.experimental: "typeBoundOps".}

proc treeFlattenLib*[T, L](x: T; leaves: var seq[L]) =
  when T is L:
    leaves.add x
  elif definedHook(T, customTreeFlatten):
    customTreeFlatten(x, leaves)
  elif T is object:
    for _, v in fieldPairs(x):
      treeFlattenLib[typeof(v), L](v, leaves)
  else:
    discard
