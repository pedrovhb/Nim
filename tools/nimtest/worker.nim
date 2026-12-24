## One framed response per request. A program can terminate the host with
## quit(0), so a successful process exit alone is insufficient.
import std/[json, os]
import compiler/[lineinfos, modulegraphs, nimeval, nimrepl, options]

type StopRequest = object of CatchableError

proc reply(data: JsonNode) =
  stdout.writeLine("nimtest\t", $data)
  stdout.flushFile()

proc serve() =
  let lib = findNimStdLibCompileTime()
  # Only expose the compiler's own library during preload. Project modules
  # must be reloaded after reset so their initializers run on the new heap.
  let session = createReplSession(
    lib / "nimtest_entry.nim",
    [lib, lib / "pure", lib / "core", lib / "pure" / "collections",
     lib / "pure" / "concurrency", lib / "posix", lib / "wrappers"],
    registerOps = false)
  defer: session.destroyReplSession()
  session.registerPureOps()
  if session.preloadModules(["std/macros"]) != @["std/macros"]:
    quit "Cannot preload std/macros"
  for path in commandLineParams():
    session.addSearchPath(absolutePath(path))
  session.setMaxSteps(50_000_000)
  session.setMaxHeapBytes(128 * 1024 * 1024)
  # The general REPL can continue semming after errors. A test request
  # needs only the first diagnostic. Continuing with a malformed transitive
  # import can reach the VM with invalid symbols and abort the worker.
  let capture = session.interp.getGraph().config.structuredErrorHook
  session.interp.registerErrorHook(
    proc(config: ConfigRef, info: TLineInfo, message: string,
         severity: Severity) {.gcsafe.} =
      capture(config, info, message, severity)
      if severity == Severity.Error:
        raise newException(StopRequest, message))
  reply(%*{"ready": true})
  var turns = 0
  for line in stdin.lines:
    let request = parseJson(line)
    inc turns
    session.reset()
    if turns mod 64 == 0: GC_fullCollect()
    let result = session.evalChunk(request["source"].getStr, request["file"].getStr)
    var errors = newJArray()
    for diag in result.diagnostics:
      if diag.severity == Severity.Error:
        errors.add(%*{"file": diag.file, "line": diag.line, "column": diag.col, "message": diag.msg})
    let retire = turns >= 256 or result.status != tsOk or errors.len != 0
    reply(%*{"id": request["id"], "status": $result.status, "stdout": result.stdoutBuf,
             "errors": errors, "retire": retire})
    if retire: break

serve()
