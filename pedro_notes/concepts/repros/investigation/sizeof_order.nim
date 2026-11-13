type
  Tiny = array[2, int]
  Large = array[20, int]
  Small = concept x
    static: echo "candidate sizeof=", sizeof(x), " alignof=", alignof(x)
    sizeof(x) <= 32
static:
  when defined(largeFirst):
    echo "large first: ", Large is Small
    echo "tiny second: ", Tiny is Small
  else:
    echo "tiny first: ", Tiny is Small
    echo "large second: ", Large is Small
  echo "concrete: ", sizeof(Tiny), " / ", sizeof(Large)
