type
  Tiny = array[2, int]
  Large = array[20, int]
when defined(typeWrapper):
  type Small = concept type T
    sizeof(T) <= 32
elif defined(tupleWrapper):
  type Small = concept x
    sizeof(tuple[first: typeof(x), second: typeof(x)]) <= 64
else:
  type Small = concept x
    sizeof(x) <= 32
static:
  when defined(largeFirst):
    echo Large is Small, " / ", Tiny is Small
  else:
    echo Tiny is Small, " / ", Large is Small
