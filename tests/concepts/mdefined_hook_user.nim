type
  CrossModLayer* = object
    w*: float
    b*: float

  CrossModBrokenLayer* = object
    w*: float

proc customTreeFlatten*(x: CrossModLayer; leaves: var seq[float]) =
  # Custom order: bias first, then weight
  leaves.add x.b
  leaves.add x.w

proc customTreeFlatten*[L](x: CrossModBrokenLayer; leaves: var seq[L]) =
  # Deliberate typo inside generic hook body — must NOT silently fall back!
  leaves.add x.nonexistentFieldForTest
