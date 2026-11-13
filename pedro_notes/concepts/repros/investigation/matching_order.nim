type Reader = object
when not defined(noIntRead):
  proc read(x: Reader; index: int): int = index
proc read(x: Reader; index: SomeInteger): string = $index
proc use(x: Reader; value: string) = discard
type Protocol[Item] = concept
  proc read(x: Self; index: int): Item
  proc use(x: Self; value: Item)
static:
  echo "inferred protocol: ", Reader is Protocol
  echo "explicit string: ", Reader is Protocol[string]
