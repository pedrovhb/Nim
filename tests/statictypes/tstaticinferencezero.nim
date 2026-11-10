discard """
  action: reject
  errormsg: "cannot infer the value of the static param 'Count'"
  matrix: "-d:leftZero; -d:rightZero; -d:zeroQuotient"
"""

when defined(leftZero):
  proc inferred[Count: static[int]](data: array[0..0 * Count, byte]): int = Count
elif defined(rightZero):
  proc inferred[Count: static[int]](data: array[0..Count * 0, byte]): int = Count
elif defined(zeroQuotient):
  proc inferred[Count: static[int]](data: array[0..5 div Count, byte]): int = Count

discard inferred([1'u8])
