discard """
  output: "structured diagnostics passed"
  joinable: false
"""

import ../../compiler/[lineinfos, msgs, options]
import std/strutils

type
  LegacyEvent = object
    msg: string
    sev: Severity

  ExEvent = object
    kind: TMsgKind
    msg: string
    sev: Severity
    outputsAtCall: set[TErrorOutput]

# 1. Both structuredErrorHook (backward-compat) and structuredErrorHookEx (typed)
block bothHooksAndWarningAsErrors:
  let conf = newConfigRef()
  conf.m.errorOutputs = {}
  conf.ideActive = true
  conf.setErrorMaxHighMaybe()
  conf.notes.incl warnUser
  conf.notes.incl hintUser

  var legacyEvents: seq[LegacyEvent] = @[]
  var exEvents: seq[ExEvent] = @[]

  conf.structuredErrorHook = proc(c: ConfigRef; info: TLineInfo; msg: string;
                                  sev: Severity) {.gcsafe.} =
    {.cast(gcsafe).}:
      legacyEvents.add LegacyEvent(msg: msg, sev: sev)

  conf.structuredErrorHookEx = proc(c: ConfigRef; info: TLineInfo; msgKind: TMsgKind;
                                    msg: string; sev: Severity) {.gcsafe.} =
    {.cast(gcsafe).}:
      exEvents.add ExEvent(kind: msgKind, msg: msg, sev: sev,
                           outputsAtCall: c.m.errorOutputs)

  # Ordinary warning & hint
  liMessage(conf, unknownLineInfo, warnUser, "plain warning", doNothing, instLoc())
  liMessage(conf, unknownLineInfo, hintUser, "plain hint", doNothing, instLoc())

  doAssert legacyEvents.len == 2
  doAssert exEvents.len == 2
  doAssert legacyEvents[0].sev == Severity.Warning
  doAssert "[User]" in legacyEvents[0].msg
  doAssert exEvents[0].kind == warnUser
  doAssert exEvents[0].msg == "plain warning"
  doAssert exEvents[0].sev == Severity.Warning

  doAssert legacyEvents[1].sev == Severity.Hint
  doAssert "[User]" in legacyEvents[1].msg
  doAssert exEvents[1].kind == hintUser
  doAssert exEvents[1].msg == "plain hint"
  doAssert exEvents[1].sev == Severity.Hint

  # Promoted warning and hint via warningAsErrors -> Severity.Error
  conf.warningAsErrors.incl warnUser
  conf.warningAsErrors.incl hintUser
  liMessage(conf, unknownLineInfo, warnUser, "promoted warn", doNothing, instLoc())
  liMessage(conf, unknownLineInfo, hintUser, "promoted hint", doNothing, instLoc())

  doAssert legacyEvents.len == 4
  doAssert exEvents.len == 4
  doAssert legacyEvents[2].sev == Severity.Error
  doAssert exEvents[2].kind == warnUser
  doAssert exEvents[2].msg == "promoted warn"
  doAssert exEvents[2].sev == Severity.Error

  doAssert legacyEvents[3].sev == Severity.Error
  doAssert exEvents[3].kind == hintUser
  doAssert exEvents[3].msg == "promoted hint"
  doAssert exEvents[3].sev == Severity.Error

  # Fatal message with silenced errorOutputs must NOT override errorOutputs to stdout/stderr
  liMessage(conf, unknownLineInfo, errFatal, "embedded fatal", doNothing, instLoc())
  doAssert legacyEvents.len == 5
  doAssert exEvents.len == 5
  doAssert exEvents[4].kind == errFatal
  doAssert exEvents[4].sev == Severity.Error
  doAssert exEvents[4].msg == "fatal error: embedded fatal"
  doAssert exEvents[4].outputsAtCall == {},
    "fatalMsgs leaked errorOutputs=" & $exEvents[4].outputsAtCall
  doAssert conf.m.errorOutputs == {}

# 2. Only structuredErrorHookEx installed (structuredErrorHook == nil)
block exOnlySilentFatal:
  let conf = newConfigRef()
  conf.m.errorOutputs = {}
  conf.ideActive = true
  conf.setErrorMaxHighMaybe()
  var captured: seq[ExEvent] = @[]
  conf.structuredErrorHookEx = proc(c: ConfigRef; info: TLineInfo; msgKind: TMsgKind;
                                    msg: string; sev: Severity) {.gcsafe.} =
    {.cast(gcsafe).}:
      captured.add ExEvent(kind: msgKind, msg: msg, sev: sev,
                           outputsAtCall: c.m.errorOutputs)

  liMessage(conf, unknownLineInfo, errFatal, "ex-only fatal", doNothing, instLoc())
  doAssert captured.len == 1
  doAssert captured[0].kind == errFatal
  doAssert captured[0].msg == "fatal error: ex-only fatal"
  doAssert captured[0].sev == Severity.Error
  doAssert captured[0].outputsAtCall == {}
  doAssert conf.m.errorOutputs == {}

# 3. Only legacy structuredErrorHook installed also keeps errorOutputs silenced on fatal
block legacyOnlySilentFatal:
  let conf = newConfigRef()
  conf.m.errorOutputs = {}
  conf.ideActive = true
  conf.setErrorMaxHighMaybe()
  var outputsDuringFatal: set[TErrorOutput] = {eStdOut, eStdErr}
  conf.structuredErrorHook = proc(c: ConfigRef; info: TLineInfo; msg: string;
                                  sev: Severity) {.gcsafe.} =
    {.cast(gcsafe).}:
      outputsDuringFatal = c.m.errorOutputs

  liMessage(conf, unknownLineInfo, errFatal, "legacy-only fatal", doNothing, instLoc())
  doAssert outputsDuringFatal == {}
  doAssert conf.m.errorOutputs == {}

echo "structured diagnostics passed"
