## Modes cover both multiplication positions, division zero RHS, and controls.
when defined(leftZero):
  proc inferred[Count: static[int]](data: array[0 * Count + 1, byte]): int = Count
elif defined(numeratorDivision):
  proc inferred[Count: static[int]](data: array[5 div Count + 1, byte]): int = Count
elif defined(nonzeroFactor):
  proc inferred[Count: static[int]](data: array[Count * 2 + 1, byte]): int = Count
elif defined(knownDivisor):
  proc inferred[Count: static[int]](data: array[Count div 2 + 1, byte]): int = Count
else:
  proc inferred[Count: static[int]](data: array[Count * 0 + 1, byte]): int = Count

when defined(explicitParameter):
  echo inferred[7]([1'u8])
elif defined(nonzeroFactor):
  when defined(nondivisible):
    echo inferred([1'u8, 2, 3, 4])
  else:
    echo inferred([1'u8, 2, 3, 4, 5, 6, 7])
elif defined(knownDivisor):
  echo inferred([1'u8, 2, 3])
else:
  echo inferred([1'u8])
