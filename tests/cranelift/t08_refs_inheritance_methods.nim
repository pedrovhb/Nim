type
  Shape = ref object of RootObj
    name: string
  Circle = ref object of Shape
    r: int
  Rect = ref object of Shape
    w, h: int

method area(s: Shape): int {.base.} = -1
method area(c: Circle): int = c.r * c.r * 3
method area(r: Rect): int = r.w * r.h

proc describe(s: Shape): string =
  if s of Circle: "Circle:" & s.name
  elif s of Rect: "Rect:" & s.name
  else: "Shape:" & s.name

var shapes: seq[Shape] = @[
  Shape(Circle(name: "c1", r: 4)),
  Shape(Rect(name: "r1", w: 5, h: 6)),
  Shape(name: "base")
]
for s in shapes:
  echo describe(s), " area=", area(s)
