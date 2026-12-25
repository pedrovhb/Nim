var log: seq[string] = @[]

proc inner(mode: int) =
  try:
    if mode == 1:
      raise newException(ValueError, "bad value")
    elif mode == 2:
      raise newException(KeyError, "missing key")
    log.add("inner_ok")
  finally:
    log.add("inner_finally:" & $mode)

proc middle(mode: int) =
  try:
    inner(mode)
  except ValueError as e:
    log.add("caught_val:" & e.msg)
  finally:
    log.add("mid_finally:" & $mode)

for m in [0, 1, 2]:
  try:
    middle(m)
  except KeyError as e:
    log.add("outer_key:" & e.msg)

for line in log:
  echo line
