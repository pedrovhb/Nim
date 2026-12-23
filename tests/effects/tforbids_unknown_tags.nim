discard """
  action: "compile"
  errormsg: "type mismatch: got <AnyTagsNoRaise>"
  line: 17
"""

# A proc type specifying `{.raises: [].}` still has unknown/unconstrained tags
# (`real[tagEffects] == nil`) and must not satisfy `{.forbids: [Blocked].}`.

type
  Blocked = object of RootEffect
  NoBlocked = proc () {.raises: [], forbids: [Blocked].}
  AnyTagsNoRaise = proc () {.raises: [].}

proc sneaky() {.tags: [Blocked], raises: [].} = discard
let f: AnyTagsNoRaise = sneaky
let g: NoBlocked = f
discard g
