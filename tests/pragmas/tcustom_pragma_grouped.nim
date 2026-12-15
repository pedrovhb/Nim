discard """
  targets: "c"
"""

import std/macros

template rangeBound*(lo, hi: int) {.pragma.}
template rangeBoundSep*(lo: int; hi: int) {.pragma.}
template mixedParams*(a, b: int; c: string; d: bool = false; e: bool = true) {.pragma.}
template defaultedGrouped*(x, y: int = 10; tag: string = "def") {.pragma.}
template genGrouped*[T](lo, hi: T) {.pragma.}
template genSingle*[T](val: T) {.pragma.}
template singleType*(T: typedesc) {.pragma.}

type
  Annotated {.rangeBound(1, 100), mixedParams(3, 4, "obj", true).} = object
    a {.rangeBound(0, 255).}: int
    b {.rangeBound(hi = 255, lo = 0).}: int
    c {.rangeBoundSep(0, 255).}: int
    d {.mixedParams(1, 2, "hi", true, false).}: int
    e {.mixedParams(c = "named", b = 20, a = 10).}: int
    f {.defaultedGrouped(5).}: int
    g {.defaultedGrouped(tag = "onlyTag").}: int
    h {.defaultedGrouped().}: int
    i {.defaultedGrouped.}: int
    j {.genGrouped(7, 9).}: int
    k {.genSingle(42).}: int
    l {.singleType(seq[int]).}: int

  GenericAnnotated[N: static int; M: static int] = object
    bounds {.rangeBound(N, M).}: int

proc annotatedProc() {.rangeBound(-5, 5), defaultedGrouped(tag = "p").} =
  discard

var gv1 {.rangeBound(11, 22).}, gv2 {.rangeBound(33, 44).}: int

var s: Annotated
doAssert s.a.getCustomPragmaVal(rangeBound) == (lo: 0, hi: 255)
doAssert s.b.getCustomPragmaVal(rangeBound) == (lo: 0, hi: 255)
doAssert s.c.getCustomPragmaVal(rangeBoundSep) == (lo: 0, hi: 255)
doAssert s.d.getCustomPragmaVal(mixedParams) == (a: 1, b: 2, c: "hi", d: true, e: false)
doAssert s.e.getCustomPragmaVal(mixedParams) == (a: 10, b: 20, c: "named", d: false, e: true)
doAssert s.f.getCustomPragmaVal(defaultedGrouped) == (x: 5, y: 10, tag: "def")
doAssert s.g.getCustomPragmaVal(defaultedGrouped) == (x: 10, y: 10, tag: "onlyTag")
doAssert s.h.getCustomPragmaVal(defaultedGrouped) == (x: 10, y: 10, tag: "def")
doAssert s.i.getCustomPragmaVal(defaultedGrouped) == (x: 10, y: 10, tag: "def")
doAssert s.j.getCustomPragmaVal(genGrouped) == (lo: 7, hi: 9)
doAssert s.k.getCustomPragmaVal(genSingle) == 42

var seqVar: s.l.getCustomPragmaVal(singleType)
seqVar.add 123
doAssert seqVar == @[123]

doAssert Annotated.getCustomPragmaVal(rangeBound) == (lo: 1, hi: 100)
doAssert s.getCustomPragmaVal(rangeBound) == (lo: 1, hi: 100)
doAssert Annotated.getCustomPragmaVal(mixedParams) == (a: 3, b: 4, c: "obj", d: true, e: true)

doAssert annotatedProc.getCustomPragmaVal(rangeBound) == (lo: -5, hi: 5)
doAssert annotatedProc.getCustomPragmaVal(defaultedGrouped) == (x: 10, y: 10, tag: "p")

doAssert gv1.getCustomPragmaVal(rangeBound) == (lo: 11, hi: 22)
doAssert gv2.getCustomPragmaVal(rangeBound) == (lo: 33, hi: 44)

var g: GenericAnnotated[4, 8]
doAssert g.bounds.getCustomPragmaVal(rangeBound) == (lo: 4, hi: 8)
