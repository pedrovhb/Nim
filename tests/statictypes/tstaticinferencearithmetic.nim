discard """
  action: run
"""

block:
  proc leftZero[Count: static[int]](data: array[0 * Count + 1, byte]): int = Count
  proc rightZero[Count: static[int]](data: array[Count * 0 + 1, byte]): int = Count
  proc zeroQuotient[Count: static[int]](data: array[5 div Count + 1, byte]): int = Count

  static:
    doAssert not compiles(leftZero([1'u8]))
    doAssert not compiles(rightZero([1'u8]))
    doAssert not compiles(zeroQuotient([1'u8]))

  # Explicit parameters do not need to invert these expressions.
  doAssert leftZero[7]([1'u8]) == 7
  doAssert rightZero[7]([1'u8]) == 7
  doAssert zeroQuotient[7]([1'u8]) == 7

block:
  proc leftFactor[Count: static[int]](data: array[2 * Count + 1, byte]): int = Count
  proc rightFactor[Count: static[int]](data: array[Count * 2 + 1, byte]): int = Count

  static:
    doAssert not compiles(leftFactor([1'u8, 2, 3, 4]))
    doAssert not compiles(rightFactor([1'u8, 2, 3, 4]))

  doAssert leftFactor([1'u8, 2, 3, 4, 5, 6, 7]) == 3
  doAssert rightFactor([1'u8, 2, 3, 4, 5, 6, 7]) == 3

block:
  proc numerator[Count: static[int]](data: array[6 div Count + 1, byte]): int = Count
  proc denominator[Count: static[int]](data: array[Count div 2 + 1, byte]): int = Count

  doAssert numerator([1'u8, 2, 3]) == 3
  # Preserve the existing choice for a non-unique integer-division solution.
  doAssert denominator([1'u8, 2, 3]) == 4
