## The lower-level registration API accepts a non-GC-safe string callback.
## This only checks the effect boundary; it does not assert thread safety.
import compiler/[nimeval, vm, vmdef]

proc installLower*(context: PCtx) =
  context.registerCallback("probe.host_api.receive",
    proc(arguments: VmArgs) =
      discard getString(arguments, 0))

when defined(upperBoundary):
  proc installUpper*(interpreter: Interpreter) =
    interpreter.implementRoutine("probe", "host_api", "receive",
      proc(arguments: VmArgs) =
        discard getString(arguments, 0))
