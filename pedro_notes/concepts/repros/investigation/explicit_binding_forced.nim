type
  PairCompatible[Item] = concept pair
    pair.left is seq[Item]
    pair.right is seq[Item]
  Same = object
    left: seq[int]
    right: seq[int]
  Different = object
    left: seq[int]
    right: seq[string]
static:
  echo "inferred: ", Same is PairCompatible, " / ", Different is PairCompatible
  echo "explicit int: ", Same is PairCompatible[int], " / ", Different is PairCompatible[int]
proc combine[Item](pair: PairCompatible[Item]): seq[Item] =
  pair.left & pair.right
echo combine(Same(left: @[1],right: @[2]))
when defined(rejectMixed):
  echo combine(Different(left: @[1],right: @["two"]))

proc requireConcept(x: PairCompatible[int]) = discard
requireConcept(Same())
