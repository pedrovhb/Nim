discard """
  cmd: "nim check --hints:off $file"
  action: reject
  errormsg: "echo [\"blocked\"] has an illegal effect: DebugIOEffect"
  line: 12
"""

{.experimental: "strictEchoEffect".}

proc pureNoIO() {.forbids: [IOEffect].} =
  debugEcho "debugEcho remains allowed as explicit escape hatch"
  echo "blocked"

pureNoIO()
