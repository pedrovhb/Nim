discard """
  cmd: "nim check --errorMax:0 --hints:off $file"
  action: "reject"
  nimout: '''
trequiresinit_inactive_branch_neg.nim(58, 32) Error: The Res type requires the following fields to be initialized: val.
trequiresinit_inactive_branch_neg.nim(58, 32) Error: expression '' has no type (or is ambiguous)
trequiresinit_inactive_branch_neg.nim(34, 7) Error: The Lin type requires the following fields to be initialized: id.
trequiresinit_inactive_branch_neg.nim(34, 7) Error: The LinCase type requires the following fields to be initialized: code.
trequiresinit_inactive_branch_neg.nim(67, 35) Error: The ResReq type requires the following fields to be initialized: meta.
trequiresinit_inactive_branch_neg.nim(67, 35) Error: expression '' has no type (or is ambiguous)
trequiresinit_inactive_branch_neg.nim(70, 22) Error: The OuterNested type requires the following fields to be initialized: x.
trequiresinit_inactive_branch_neg.nim(70, 22) Error: expression '' has no type (or is ambiguous)
'''
"""

type
  Lin {.requiresInit.} = object
    id: int
    tag: string = "x"

  PlainReq {.requiresInit.} = object
    id: int

  LinCase {.requiresInit.} = object
    case active: bool
    of true:
      payload: string
    of false:
      code: int

  Res[T, E] = object
    case ok: bool
    of true:
      val: T
    of false:
      err: E

  ResReq[T, E] {.requiresInit.} = object
    meta: int
    case ok: bool
    of true:
      val: T
    of false:
      err: E

  OuterNested = object
    case a: bool
    of true:
      case b: bool
      of true:
        x: PlainReq
      of false:
        y: int
    of false:
      z: int

proc badActivePlain() =
  discard Res[PlainReq, string](ok: true)

proc badActiveDefaultField() =
  discard Res[Lin, string](ok: true)

proc badActiveNestedCase() =
  discard Res[LinCase, string](ok: true)

proc badNonVariantMissing() =
  discard ResReq[PlainReq, string](ok: false, err: "e")

proc badNestedActiveBranch() =
  discard OuterNested(a: true, b: true)
