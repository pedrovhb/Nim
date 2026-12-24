discard """
  matrix: "--mm:orc; --mm:arc"
  output: '''
rt-endian-ok
rt-endian-rev-ok
vm-or-false:rt
vm-or-true:always
not-nimvm-or-false:rt
double-not:rt
not-paren:rt
and-false-folded:else
false-and-not-nimvm:else
c-only:1
compiles-missing:else
taut-contra:taut:contra-else
generic-f32:rt-f32
generic-i32:other
generic-rev-f32:rt-f32
expr-when:100
mixed-num:1:2
multi-elif:rt-match
xor-eq:rt-xor:rt-eq:rt-neq
system-qual:rt-sys
'''
"""

# Verify boolean folding of `nimvm` in `when` statements and expressions
# across both VM (`const`/`static`) and native C (`--mm:orc` and `--mm:arc`).

const
  IsLittleEndian = cpuEndian == littleEndian
  AlwaysTrue = true
  AlwaysFalse = false

proc cOnlyHelper(x: cint): cint {.importc: "abs", header: "<stdlib.h>".}

proc testNotNimvmAndConst(): string =
  when not nimvm and cpuEndian == littleEndian:
    "rt-le"
  elif not nimvm and cpuEndian == bigEndian:
    "rt-be"
  else:
    "vm"

proc testConstAndNotNimvm(): string =
  when cpuEndian == littleEndian and not nimvm:
    "rt-le-rev"
  elif (cpuEndian == bigEndian) and not nimvm:
    "rt-be-rev"
  else:
    "vm-rev"

proc testNimvmOrDefinedFalse(): string =
  when nimvm or defined(nimvm_nonexistent_flag_w4):
    "vm"
  else:
    "rt"

proc testNimvmOrTrue(): string =
  when nimvm or AlwaysTrue:
    "always"
  else:
    "never"

proc testNotNimvmOrFalse(): string =
  when not (nimvm or AlwaysFalse):
    "rt"
  else:
    "vm"

proc testDoubleNot(): string =
  when not (not nimvm):
    "vm"
  else:
    "rt"

proc testParenNotNimvm(): string =
  when (not nimvm) and (sizeof(int) >= 4):
    "rt"
  else:
    "vm"

proc testNotNimvmAndFalseFoldsOut(): string =
  # Entire `when` arm must be folded away without semantic checking.
  when not nimvm and AlwaysFalse:
    nonExistentSymbolThatMustNotBeChecked()
  else:
    "else"

proc testShortCircuitFalseAndNotNimvm(): string =
  # Short-circuits on left-hand `false` before inspecting right-hand side.
  when defined(nimvm_nonexistent_flag_w4) and not nimvm:
    anotherNonExistentSymbol()
  else:
    "else"

proc testCompilesCOnly(): int =
  when not nimvm and compiles(cOnlyHelper(cint(-1))):
    int(cOnlyHelper(cint(-1)))
  else:
    99

proc testCompilesMissing(): string =
  when not nimvm and compiles(definitelyMissingProcW4()):
    definitelyMissingProcW4()
  else:
    "else"

proc testTautologyAndContradiction(): string =
  let t =
    when nimvm or not nimvm:
      "taut"
    else:
      neverCheckedTautologyDeadBranch()
  let c =
    when nimvm and not nimvm:
      neverCheckedContradictionDeadBranch()
    else:
      "contra-else"
  t & ":" & c

proc testGenericWhen[T](x: T): string =
  when not nimvm and (T is float32):
    "rt-f32"
  elif nimvm and (T is float32):
    "vm-f32"
  else:
    "other"

proc testGenericWhenRev[T](x: T): string =
  when (T is float32) and not nimvm:
    "rt-f32"
  elif (T is float32) and nimvm:
    "vm-f32"
  else:
    "other"

proc testExprWhen(): int =
  result =
    when not nimvm and AlwaysTrue:
      100
    else:
      200

proc testMixedNumericWhen(): tuple[a, b: int64] =
  let a =
    when not nimvm and AlwaysTrue:
      1
    else:
      2'i64
  let b =
    when not nimvm and AlwaysTrue:
      2'i64
    else:
      1
  (a, b)

proc testMultiElif(): string =
  when defined(nimvm_nonexistent_flag_w4):
    "bad"
  elif not nimvm and (cpuEndian == littleEndian or cpuEndian == bigEndian):
    "rt-match"
  elif nimvm:
    "vm-arm"
  else:
    "fallback"

proc testXorEqNeq(): string =
  let a =
    when nimvm xor true:
      "rt-xor"
    else:
      "vm-xor"
  let b =
    when nimvm == false:
      "rt-eq"
    else:
      "vm-eq"
  let c =
    when nimvm != true:
      "rt-neq"
    else:
      "vm-neq"
  a & ":" & b & ":" & c

proc testSystemQualified(): string =
  when not system.nimvm and AlwaysTrue:
    "rt-sys"
  else:
    "vm-sys"

proc testNoElseNotNimvm(): int =
  result = 10
  when not nimvm and AlwaysTrue:
    result = 20

proc testShadowedNimvm(): string =
  const nimvm = false
  when not nimvm and AlwaysTrue:
    "shadowed-true"
  else:
    "shadowed-false"

proc testVmScopeIsolation(): int =
  # `x` in the `else` (VM) branch of `when not nimvm:` must not leak to runtime.
  when not nimvm and AlwaysTrue:
    let x = 7
    x
  else:
    let x = 13
    x

# Compile-time VM checks
const
  ctNotNimvmAnd = testNotNimvmAndConst()
  ctConstAndNotNimvm = testConstAndNotNimvm()
  ctOrFalse = testNimvmOrDefinedFalse()
  ctOrTrue = testNimvmOrTrue()
  ctNotOrFalse = testNotNimvmOrFalse()
  ctDoubleNot = testDoubleNot()
  ctParen = testParenNotNimvm()
  ctAndFalse = testNotNimvmAndFalseFoldsOut()
  ctShortCircuit = testShortCircuitFalseAndNotNimvm()
  ctCOnly = testCompilesCOnly()
  ctCompilesMissing = testCompilesMissing()
  ctTautContra = testTautologyAndContradiction()
  ctGenF32 = testGenericWhen(1.0'f32)
  ctGenI32 = testGenericWhen(1'i32)
  ctGenRevF32 = testGenericWhenRev(1.0'f32)
  ctExprWhen = testExprWhen()
  ctMixedNum = testMixedNumericWhen()
  ctMultiElif = testMultiElif()
  ctXorEqNeq = testXorEqNeq()
  ctSysQual = testSystemQualified()
  ctNoElse = testNoElseNotNimvm()
  ctShadowed = testShadowedNimvm()
  ctScopeIso = testVmScopeIsolation()

static:
  doAssert ctNotNimvmAnd == "vm"
  doAssert ctConstAndNotNimvm == "vm-rev"
  doAssert ctOrFalse == "vm"
  doAssert ctOrTrue == "always"
  doAssert ctNotOrFalse == "vm"
  doAssert ctDoubleNot == "vm"
  doAssert ctParen == "vm"
  doAssert ctAndFalse == "else"
  doAssert ctShortCircuit == "else"
  doAssert ctCOnly == 99
  doAssert ctCompilesMissing == "else"
  doAssert ctTautContra == "taut:contra-else"
  doAssert ctGenF32 == "vm-f32"
  doAssert ctGenI32 == "other"
  doAssert ctGenRevF32 == "vm-f32"
  doAssert ctExprWhen == 200
  doAssert ctMixedNum == (2'i64, 1'i64)
  doAssert ctMultiElif == "vm-arm"
  doAssert ctXorEqNeq == "vm-xor:vm-eq:vm-neq"
  doAssert ctSysQual == "vm-sys"
  doAssert ctNoElse == 10
  doAssert ctShadowed == "shadowed-true"
  doAssert ctScopeIso == 13
  # Declarations in the VM branch of `when not nimvm:` must not leak to runtime.
  doAssert not compiles(block:
    proc leakCheck() =
      when not nimvm and AlwaysTrue:
        discard
      else:
        var vmOnlyVar = 1
      discard vmOnlyVar
    leakCheck())
  # Invalid non-boolean uses of `nimvm` must still be rejected.
  doAssert not compiles(block:
    let bad = nimvm
    discard bad)
  doAssert not compiles(block:
    when int(nimvm) == 1:
      discard)

# Runtime checks
doAssert testNotNimvmAndConst() == (if IsLittleEndian: "rt-le" else: "rt-be")
doAssert testConstAndNotNimvm() == (if IsLittleEndian: "rt-le-rev" else: "rt-be-rev")
doAssert testNoElseNotNimvm() == 20
doAssert testShadowedNimvm() == "shadowed-true"
doAssert testVmScopeIsolation() == 7

let rtMixed = testMixedNumericWhen()
doAssert rtMixed == (1'i64, 2'i64)

echo "rt-endian-ok"
echo "rt-endian-rev-ok"
echo "vm-or-false:", testNimvmOrDefinedFalse()
echo "vm-or-true:", testNimvmOrTrue()
echo "not-nimvm-or-false:", testNotNimvmOrFalse()
echo "double-not:", testDoubleNot()
echo "not-paren:", testParenNotNimvm()
echo "and-false-folded:", testNotNimvmAndFalseFoldsOut()
echo "false-and-not-nimvm:", testShortCircuitFalseAndNotNimvm()
echo "c-only:", testCompilesCOnly()
echo "compiles-missing:", testCompilesMissing()
echo "taut-contra:", testTautologyAndContradiction()
echo "generic-f32:", testGenericWhen(1.0'f32)
echo "generic-i32:", testGenericWhen(1'i32)
echo "generic-rev-f32:", testGenericWhenRev(1.0'f32)
echo "expr-when:", testExprWhen()
echo "mixed-num:", rtMixed.a, ":", rtMixed.b
echo "multi-elif:", testMultiElif()
echo "xor-eq:", testXorEqNeq()
echo "system-qual:", testSystemQualified()
