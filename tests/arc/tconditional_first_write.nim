discard """
  matrix: "--mm:arc --exceptions:goto; --mm:orc --exceptions:goto; --mm:arc --exceptions:setjmp; --mm:orc --exceptions:setjmp"
  output: "conditional ownership remains collectible"
"""

# Definite initialization answers whether every path initialized a variable.
# Omitting destination destruction needs the stronger fact that no path did.
var created, destroyed: int

proc newId(): int =
  inc created
  result = created

type Payload = object
  id: int

proc `=destroy`(value: var Payload) =
  if value.id != 0: inc destroyed

type Item = ref Payload

proc makeItem(): Item =
  result = Item(id: newId())

proc afterIf(initialize: bool) =
  var value: Item
  if initialize: value = makeItem()
  value = makeItem()
  doAssert value.id == created

proc afterIfElse(initialize: bool) =
  var value: Item
  if initialize:
    value = makeItem()
  else:
    discard
  value = makeItem()
  doAssert value.id == created

proc afterExhaustiveIf(first: bool) =
  var value: Item
  if first: value = makeItem()
  else: value = makeItem()
  value = makeItem()
  doAssert value.id == created

proc afterCase(choice: int) =
  var value: Item
  case choice
  of 0: value = makeItem()
  of 1: discard
  else: discard
  value = makeItem()
  doAssert value.id == created

proc afterFor(count: int) =
  var value: Item
  for i in 0 ..< count:
    value = makeItem()
  value = makeItem()
  doAssert value.id == created

proc afterWhile(count: int) =
  var value: Item
  var i = 0
  while i < count:
    value = makeItem()
    inc i
  value = makeItem()
  doAssert value.id == created

proc afterTry(fail: bool) =
  var value: Item
  try:
    value = makeItem()
    if fail: raise newException(ValueError, "after owning assignment")
  except ValueError:
    discard
  value = makeItem()
  doAssert value.id == created

type Holder = object
  item: Item
  text: string

proc afterFieldWrite(initialize: bool) =
  var value: Holder
  if initialize: value.item = makeItem()
  value = Holder(item: makeItem(), text: "replacement")
  doAssert value.item.id == created and value.text == "replacement"

proc afterNew(initialize: bool) =
  var value: Item
  if initialize:
    new(value)
    value.id = newId()
  value = makeItem()
  doAssert value.id == created

proc assignThroughArgument(value: var Item) =
  value = makeItem()

proc afterMutableArgument(initialize: bool) =
  var value: Item
  if initialize: assignThroughArgument(value)
  value = makeItem()
  doAssert value.id == created

proc afterAddressEscape() =
  var value: Item
  let alias = addr value
  alias[] = makeItem()
  value = makeItem()
  doAssert value.id == created

# A proven first assignment still bypasses a custom sink, and a branch that
# never initialized the variable can safely receive a later owning value.
var sinkCalls: int
type Hooked = object
  id: int

proc `=destroy`(value: var Hooked) =
  if value.id != 0: inc destroyed
proc `=copy`(dest: var Hooked; source: Hooked) {.error.}
proc `=sink`(dest: var Hooked; source: Hooked) =
  inc sinkCalls
  `=destroy`(dest)
  dest.id = source.id

proc actualFirstWrite() =
  var value: Hooked
  value = Hooked(id: newId())
  doAssert sinkCalls == 0
  doAssert value.id == created

proc conditionalHook(initialize: bool) =
  var value: Hooked
  if initialize: value = Hooked(id: newId())
  value = Hooked(id: newId())
  doAssert value.id == created

proc freshLoopLocals(count: int) =
  let calls = sinkCalls
  for i in 0 ..< count:
    var value: Hooked
    value = Hooked(id: newId())
    doAssert sinkCalls == calls
    doAssert value.id == created

template balanced(body: untyped) =
  body
  doAssert created == destroyed

balanced actualFirstWrite()
balanced afterAddressEscape()
for initialize in [true, false]:
  balanced afterIf(initialize)
  balanced afterIfElse(initialize)
  balanced afterExhaustiveIf(initialize)
  balanced afterTry(initialize)
  balanced afterFieldWrite(initialize)
  balanced afterNew(initialize)
  balanced afterMutableArgument(initialize)
  balanced conditionalHook(initialize)
for choice in 0 .. 2:
  balanced afterCase(choice)
for count in [0, 1, 3]:
  balanced afterFor(count)
  balanced afterWhile(count)
  balanced freshLoopLocals(count)

echo "conditional ownership remains collectible"
