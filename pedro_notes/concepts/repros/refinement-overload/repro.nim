type
  HasLength = concept x
    x.len is int
  HasCharacter = concept x
    x is HasLength
    x[0] is char
proc choose(x: HasLength): string = "length"
proc choose(x: HasCharacter): string = "character"
echo choose("abc")
