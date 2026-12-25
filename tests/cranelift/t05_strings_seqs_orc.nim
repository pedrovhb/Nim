var destroys = 0
var copies = 0
var sinks = 0

type
  Tracked = object
    id: int
    label: string

proc `=destroy`(x: Tracked) =
  if x.id != 0:
    inc destroys
  `=destroy`(x.label)

proc `=copy`(dest: var Tracked, src: Tracked) =
  if dest.id != 0:
    inc destroys
  dest.id = src.id
  dest.label = src.label
  inc copies

proc `=sink`(dest: var Tracked, src: Tracked) =
  if dest.id != 0:
    inc destroys
  dest.id = src.id
  dest.label = src.label
  inc sinks

proc sumOpen(xs: openArray[int]): int =
  for x in xs: result += x

proc runScope() =
  var s = "hello"
  s.add(" world")
  s.add('!')
  echo "str=", s, " len=", s.len, " slice=", s[0..4]

  var nums: seq[int] = @[]
  for i in 1..10:
    nums.add(i * i)
  echo "seqlen=", nums.len, " sum=", sumOpen(nums), " sub=", sumOpen(nums[2..5])

  var ts: seq[Tracked] = @[]
  ts.add(Tracked(id: 1, label: "one"))
  ts.add(Tracked(id: 2, label: "two"))
  var tcopy = ts[0]
  echo "tcopy=", tcopy.id, ":", tcopy.label

runScope()
echo "orc_destroyed=", destroys >= 3, " copies=", copies
