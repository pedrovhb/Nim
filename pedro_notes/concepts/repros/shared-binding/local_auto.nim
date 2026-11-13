type
  PairCompatible = concept pair
    type Item = auto
    pair.left is seq[Item]
    pair.right is seq[Item]
  Same = object
    left: seq[int]
    right: seq[int]
  Different = object
    left: seq[int]
    right: seq[string]
static:
  echo Same is PairCompatible, " / ", Different is PairCompatible
