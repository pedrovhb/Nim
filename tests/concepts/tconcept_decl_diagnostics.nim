discard """
  cmd: "nim check --errorMax:0 --hints:off $file"
  action: "reject"
  nimout: '''
concept 'Widget' failed for 'Missing': no matching 'proc touch(x: var Missing)'
concept 'Widget' failed for 'BadVar': unsatisfied requirement 'proc touch(x: var BadVar)'
    candidate 'proc touch(x: BadVar)' failed: param 1 ('x'): expected 'var BadVar', got 'BadVar'
concept 'Consumer' failed for 'BadSink': unsatisfied requirement 'proc finish(x: sink BadSink): int'
    candidate 'proc finish(x: BadSink): int' failed: param 1 ('x'): expected 'sink BadSink', got 'BadSink'
concept 'Widget' failed for 'BadRet': unsatisfied requirement 'proc render(x: BadRet): string'
    candidate 'proc render(x: BadRet): int' failed: return type: expected 'string', got 'int'
concept 'Adder' failed for 'BadArity': unsatisfied requirement 'proc addVal(x: var BadArity, v: int)'
    candidate 'proc addVal(x: var BadArity)' failed: expected 2 param(s), got 1
concept 'PureMetric' failed for 'Impure': unsatisfied requirement 'func score(x: Impure): int'
    candidate 'proc score(x: Impure): int' failed: missing '{.noSideEffect.}'
'''
"""

type
  Widget = concept
    proc render(x: Self): string
    proc touch(x: var Self)

  Consumer = concept
    proc finish(x: sink Self): int

  Adder = concept
    proc addVal(x: var Self, v: int)

  PureMetric = concept
    func score(x: Self): int

  Missing = object
    id: int

  BadVar = object
    id: int

  BadSink = object
    id: int

  BadRet = object
    id: int

  BadArity = object
    n: int

  Impure = object
    n: int

proc render(x: Missing): string = $x.id

proc render(x: BadVar): string = $x.id
proc touch(x: BadVar) = discard

proc finish(x: BadSink): int = x.id

proc render(x: BadRet): int = x.id

proc addVal(x: var BadArity) = inc x.n

var g = 0
proc score(x: Impure): int =
  inc g
  x.n + g

proc useWidget[T: Widget](x: var T): string =
  touch(x)
  render(x)

proc runConsumer[T: Consumer](x: sink T): int =
  finish(x)

proc useWidgetDirect(x: Widget): string =
  render(x)

proc useAdder[T: Adder](x: var T) =
  addVal(x, 1)

proc evalMetric[T: PureMetric](x: T): int =
  score(x)

var m = Missing(id: 1)
discard useWidget(m)

var bv = BadVar(id: 2)
discard useWidget(bv)

discard runConsumer(BadSink(id: 3))
discard useWidgetDirect(BadRet(id: 4))

var ba = BadArity()
useAdder(ba)

discard evalMetric(Impure(n: 5))
