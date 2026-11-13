type
  Tiny = array[2, int]
  Large = array[20, int]
  FalseConcept = concept x
    false
  SizeConst = concept x
    const bytes = sizeof(type(x))
    bytes <= 32
  SizeAssert = concept x
    static: doAssert sizeof(type(x)) <= 32
  Nonempty = concept x
    x.len > 0
static:
  echo "literal false: ", Tiny is FalseConcept
  echo "size const: ", Tiny is SizeConst, " / ", Large is SizeConst
  echo "size assert: ", Tiny is SizeAssert, " / ", Large is SizeAssert
  echo "seq runtime length: ", seq[int] is Nonempty
