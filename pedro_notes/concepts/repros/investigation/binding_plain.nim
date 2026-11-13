type
  Same = object
    left: seq[int]
    right: seq[int]
  Different = object
    left: seq[int]
    right: seq[string]
  PlainAuto = concept x
    type Item = auto
    x.left is seq[Item]
    x.right is seq[Item]
  ExplicitAlias = concept x
    type Item = typeof(x.left[0])
    x.right is seq[Item]
  DirectEquality = concept x
    typeof(x.left) is typeof(x.right)
static:
  echo "auto: ", Same is PlainAuto, " / ", Different is PlainAuto
  echo "alias: ", Same is ExplicitAlias, " / ", Different is ExplicitAlias
  echo "direct: ", Same is DirectEquality, " / ", Different is DirectEquality
