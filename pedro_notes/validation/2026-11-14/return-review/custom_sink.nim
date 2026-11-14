## Independent review: explicit return replacement with user-defined sink hooks.
## Counts real native allocations, so collection cannot hide a lost owner.
var released: array[16, int]
var sinkCalls: int

type Resource = object
  id: int
  data: ptr int

proc `=destroy`(value: var Resource) =
  if value.data != nil:
    doAssert value.data[] == value.id * 100
    inc released[value.id]
    dealloc(value.data)
    value.data = nil
    value.id = 0

proc `=copy`(dest: var Resource; src: Resource) {.error.}

proc `=sink`(dest: var Resource; src: Resource) =
  inc sinkCalls
  `=destroy`(dest)
  dest.id = src.id
  dest.data = src.data

proc makeResource(id: int): Resource =
  result.id = id
  result.data = cast[ptr int](alloc0(sizeof(int)))
  result.data[] = id * 100

proc replaceOwned(): Resource =
  result = makeResource(1)
  return makeResource(2)

proc returnMovedLocal(): Resource =
  result = makeResource(3)
  var replacement = makeResource(4)
  return move(replacement)

type Wrapped = object
  resource: Resource
  text: string

proc returnAggregate(): Wrapped =
  result = Wrapped(resource: makeResource(5), text: "old")
  return Wrapped(resource: makeResource(6), text: result.text & " replacement")

proc explicitSelfMove(): Resource =
  result = makeResource(7)
  return move(result)

proc replaceFromSink(source: sink Resource): Resource =
  result = makeResource(8)
  return source

proc exercise() =
  block:
    let calls = sinkCalls
    let value = replaceOwned()
    doAssert value.id == 2 and value.data[] == 200
    doAssert released[1] == 1 and released[2] == 0
    doAssert sinkCalls > calls
  block:
    let value = returnMovedLocal()
    doAssert value.id == 4 and value.data[] == 400
    doAssert released[3] == 1 and released[4] == 0
  block:
    let value = returnAggregate()
    doAssert value.resource.id == 6 and value.resource.data[] == 600
    doAssert value.text == "old replacement"
    doAssert released[5] == 1 and released[6] == 0
  block:
    let value = explicitSelfMove()
    doAssert value.id == 7 and value.data[] == 700
    doAssert released[7] == 0
  block:
    let value = replaceFromSink(makeResource(9))
    doAssert value.id == 9 and value.data[] == 900
    doAssert released[8] == 1 and released[9] == 0

exercise()
for id in 1 .. 9:
  doAssert released[id] == 1
echo "custom sink return ownership ok"
