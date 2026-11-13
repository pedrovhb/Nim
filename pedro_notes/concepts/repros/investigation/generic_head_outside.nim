import std/typetraits
type Box[T] = object
  item: T
when defined(inlineHead):
  type NewBox = genericHead(Box[int])[string]
elif defined(namedHead):
  type
    Head = genericHead(Box[int])
    NewBox = Head[string]
else:
  type NewBox = stripGenericParams(Box[int])[string]
static: echo NewBox is Box[string]
