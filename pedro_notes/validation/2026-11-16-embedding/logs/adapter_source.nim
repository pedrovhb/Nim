import std/[os, times]
var total = 10
proc add(x: int): int =
  total += x
  total
proc add(): int =
  inc total
  total
proc identity[T](x: T): T = x
proc touch() = inc total
proc text(): string = "hello"
