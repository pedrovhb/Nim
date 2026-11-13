type
  IsItem[Item] = concept x
    x is Item
  IsSeq[Item] = concept x
    x is seq[Item]
  HasItem[Item] = concept x
    x.item is Item
  HasSeq[Item] = concept x
    x.items is seq[Item]
  HasTwo[Item] = concept x
    x.left is seq[Item]
    x.right is seq[Item]
  IntBox = object
    item: int
    items: seq[int]
    left, right: seq[int]
static:
  echo "plain: ", int is IsItem[int], " / ", int is IsItem
  echo "seq: ", seq[int] is IsSeq[int], " / ", seq[int] is IsSeq
  echo "field: ", IntBox is HasItem[int], " / ", IntBox is HasItem
  echo "seq field: ", IntBox is HasSeq[int], " / ", IntBox is HasSeq
  echo "two seq fields: ", IntBox is HasTwo[int], " / ", IntBox is HasTwo
