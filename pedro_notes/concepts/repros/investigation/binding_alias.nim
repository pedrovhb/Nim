type
  HasSeq[Item] = concept x
    x is seq[Item]
  Fixed = HasSeq[int]
static:
  echo seq[int] is Fixed
  echo seq[int] is HasSeq[int]
  echo seq[int] is HasSeq
