## Reduced API compatibility probe. The integer control type-checks.
import compiler/[nimeval, vm, vmdef]

proc installCallback*(interpreter: Interpreter) =
  interpreter.implementRoutine("probe", "host_api", "receive",
    proc(arguments: VmArgs) {.gcsafe.} =
      when defined(integerControl):
        discard getInt(arguments, 0)
      else:
        discard getString(arguments, 0)
  )
