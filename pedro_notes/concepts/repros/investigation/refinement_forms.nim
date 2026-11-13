type
  HasLength = concept x
    x.len is int
  HasCharacter = concept x
    x is HasLength
    x[0] is char
  HasInherited = concept x of HasLength
    x[0] is char
proc choose(x: HasLength): string = "length"
when defined(inherited):
  proc choose(x: HasInherited): string = "inherited"
else:
  proc choose(x: HasCharacter): string = "character"
static:
  echo "matches: ", string is HasLength, " / ", string is HasCharacter, " / ", string is HasInherited
  echo "dispatch compiles: ", compiles(choose("abc"))
when defined(force):
  echo choose("abc")
