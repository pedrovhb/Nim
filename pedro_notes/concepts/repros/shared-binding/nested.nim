type
  Enumerable[Item] = concept collection
    for item in collection:
      item is Item
  SameItems = concept pair
    pair.left is Enumerable
    pair.right is Enumerable
  IndependentItems = concept pair
    pair.left is distinct Enumerable
    pair.right is distinct Enumerable
  Same = object
    left: seq[int]
    right: seq[int]
  Different = object
    left: seq[int]
    right: seq[string]
static:
  echo "same items: ", Same is SameItems, " / ", Different is SameItems
  echo "independent items: ", Same is IndependentItems, " / ", Different is IndependentItems
