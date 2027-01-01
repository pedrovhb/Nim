discard """
  cmd: "nim check --errorMax:0 --hints:off $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
tnimcheck_linear_uncalled.nim(20, 19) Error: '=destroy' is not available for type <LinTok>; routine: badExported; LinTok leak
tnimcheck_linear_uncalled.nim(23, 17) Error: '=destroy' is not available for type <LinTok>; routine: badPrivate; LinTok leak
'''
"""

type
  LinTok* = object
    id: int

proc `=copy`(dst: var LinTok, src: LinTok) {.error: "LinTok no copy".}
proc `=destroy`(x: LinTok) {.error: "LinTok leak".}

# Uncalled exported and private procs must still be checked by `nim check`
# (unlike demand-driven DCE in `nim c` / `nim js`).
proc badExported*(tok: sink LinTok) =
  discard tok

proc badPrivate(tok: sink LinTok) =
  discard tok
