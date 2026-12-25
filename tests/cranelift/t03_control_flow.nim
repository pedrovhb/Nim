proc fib(n: int): int =
  if n <= 1: return n
  return fib(n - 1) + fib(n - 2)

proc classify(x: int): string =
  case x
  of 0: "zero"
  of 1..5: "small"
  of 6, 8, 10: "even_mid"
  else: "other"

proc matchStr(s: string): int =
  case s
  of "alpha": 1
  of "beta", "gamma": 2
  of "delta": 3
  else: -1

echo "fib10=", fib(10)
for i in 0..11:
  stdout.write(classify(i), ",")
echo ""
echo "str:", matchStr("alpha"), " ", matchStr("gamma"), " ", matchStr("delta"), " ", matchStr("omega")

var acc = 0
block outer:
  for i in 0..10:
    for j in 0..10:
      if i * j > 20:
        acc = i * 100 + j
        break outer
echo "break=", acc
