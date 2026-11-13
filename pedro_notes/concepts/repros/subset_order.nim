## Reproducer for the manual's reversed "Concept subset matching" explanation.
type
  Readable = concept
    proc read(value: Self): int

  SizedReadable = concept
    proc read(value: Self): int
    proc len(value: Self): int

  Packet = object
    payload: int

proc read(value: Packet): int = value.payload
proc len(value: Packet): int = 1

proc choose(value: Readable): string = "Readable"
proc choose(value: SizedReadable): string = "SizedReadable"

echo choose(Packet(payload: 42))
