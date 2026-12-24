## Registration and reporting shared by the native and VM drivers.
import std/macros

type
  Body = proc() {.closure.}
  Case = object
    file, suite, name: string
    line: int
    run: Body
  Status = enum passed, failed, skipped
  Result = object
    state: Status
    file, message, expected, actual: string
    line: int
  StopCase = object of CatchableError

var
  cases: seq[Case]
  current: Result
  checkpoints: seq[string]
  active: bool

proc register(file: string, line: int, suite, name: string, body: Body) =
  cases.add Case(file: file, line: line, suite: suite, name: name, run: body)

proc recordFailure(file: string, line: int, message: string, expected = "", actual = "") =
  if not active:
    raise newException(AssertionDefect, file & ":" & $line & " " & message)
  if current.state == failed: return
  current = Result(state: failed, file: file, line: line, message: message,
                   expected: expected, actual: actual)
  for x in checkpoints: current.message.add "\n" & x

proc checkpoint*(message: string) =
  checkpoints.add message

template suite*(title: string, body: untyped) {.dirty.} =
  block:
    let enclosing = when declared(nimtestSuite): nimtestSuite & "/" else: ""
    let nimtestSuite {.used.} = enclosing & title
    template setup(code: untyped) {.dirty, used.} =
      template nimtestSetup() {.dirty, used.} = code
    template teardown(code: untyped) {.dirty, used.} =
      template nimtestTeardown() {.dirty, used.} = code
    body

template test*(title: string, body: untyped) {.dirty.} =
  bind register
  block:
    const origin = instantiationInfo(fullPaths = true)
    let group = when declared(nimtestSuite): nimtestSuite else: ""
    register(origin.filename, origin.line, group, title, proc() =
      when declared(nimtestSetup): nimtestSetup()
      when declared(nimtestTeardown):
        defer: nimtestTeardown()
      body)

template fail*(message = "explicit failure") =
  const loc = instantiationInfo(fullPaths = true)
  recordFailure(loc.filename, loc.line, message)

template skip*(reason = "skipped") =
  if current.state != failed:
    current.state = skipped
    current.message = reason
  raise newException(StopCase, "skipped")

template require*(condition: untyped) =
  if not condition:
    const loc = instantiationInfo(fullPaths = true)
    recordFailure(loc.filename, loc.line, astToStr(condition), "true", "false")
    raise newException(StopCase, "required condition failed")

template expect*(error: typedesc, body: untyped) =
  block:
    var caught = false
    try:
      body
    except error:
      caught = true
    if not caught:
      const loc = instantiationInfo(fullPaths = true)
      recordFailure(loc.filename, loc.line, "expected " & astToStr(error))

macro check*(condition: untyped): untyped =
  ## Store only the first failure. Evaluate scalar operands once and report
  ## both values. Leave overloaded or type-directed expressions intact.
  if condition.kind == nnkStmtList:
    result = newStmtList()
    for child in condition:
      if child.kind != nnkCommentStmt:
        result.add newCall(bindSym"check", child)
    return
  let location = condition.lineInfoObj
  let file = newLit(location.filename)
  let line = newLit(location.line)
  let text = newLit(condition.repr)
  let basic = quote do:
    if not (`condition`):
      recordFailure(`file`, `line`, `text`, "true", "false")
  if condition.kind == nnkInfix and condition[0].eqIdent("=="):
    let left = condition[1]
    let right = condition[2]
    result = quote do:
      block:
        when typeof(`left`) is (SomeNumber | string | bool | char) and
            typeof(`right`) is typeof(`left`):
          let actual = `left`
          let expected = `right`
          if not (actual == expected):
            recordFailure(`file`, `line`, `text`, $expected, $actual)
        else:
          `basic`
  else:
    result = basic

proc matches(name, pattern: string): bool =
  if pattern.len == 0: return true
  var i, j, retry: int
  var star = -1
  while i < name.len:
    if j < pattern.len and pattern[j] == '*':
      star = j
      retry = i
      inc j
    elif j < pattern.len and pattern[j] in {'?', name[i]}:
      inc i
      inc j
    elif star >= 0:
      inc retry
      i = retry
      j = star + 1
    else:
      return false
  while j < pattern.len and pattern[j] == '*': inc j
  j == pattern.len

proc field(text: string): string =
  const hex = "0123456789abcdef"
  for c in text:
    result.add hex[ord(c) shr 4]
    result.add hex[ord(c) and 15]

proc runAll*(pattern: string): string =
  ## An exact terminator is required even when all cases are silent.
  var count = 0
  for t in cases:
    let name = if t.suite.len > 0: t.suite & "/" & t.name else: t.name
    if not (matches(name, pattern) or matches(t.name, pattern)): continue
    current = Result(state: passed, file: t.file, line: t.line)
    checkpoints.setLen(0)
    active = true
    try:
      t.run()
    except StopCase:
      discard # skip or failed require already recorded the outcome
    except Exception as err:
      recordFailure(t.file, t.line, err.msg)
    finally:
      active = false
    result.add "nt/1\t" & $current.state & "\t" & $current.line
    for text in [t.file, current.file, name, current.message, current.expected, current.actual]:
      result.add '\t'
      result.add field(text)
    result.add '\n'
    inc count
  result.add "nt/end\t" & $count
