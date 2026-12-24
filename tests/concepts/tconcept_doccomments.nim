discard """
  matrix: "; --experimental:typeBoundOps"
  output: '''
base:42:ok
derived:42:ok:1.5
generic:10:20
inline:99:tag
overload:derived
'''
"""

# Verify `##` doc comments (top, middle, bottom, consecutive, block, trailing,
# generic, and inherited) inside new-style `concept` bodies both with and
# without `--experimental:typeBoundOps`.

type
  DocumentedBase* = concept ## Inline header doc comment
    ## Top doc comment inside concept body.
    ## Second consecutive top doc line.
    proc value(x: Self): int
    ## Middle doc comment between routines.

    ##[ Multiline block doc comment
        in the middle of a concept body. ]##
    func label(x: Self): string
    ## Bottom doc comment after final routine.

  DocumentedDerived* = concept of DocumentedBase ## Inline after `of`
    ## Top doc comment in derived concept.
    proc weight(x: Self): float
    ## Bottom doc comment in derived concept.

  DocOnlyDerived* = concept of DocumentedBase
    ## Derived concept whose body contains only doc comments.

  DocumentedGeneric*[T] = concept
    ## Top doc in generic concept.
    proc get(x: Self): T
    ## Middle doc in generic concept.
    proc put(x: var Self, v: T)
    ## Bottom doc in generic concept.

  TrailingInlineDoc* = concept
    proc code(x: Self): int ## Trailing doc on proc
    ## Middle doc between inline-documented routines
    func name(x: Self): string ## Trailing doc on func
    ## Final trailing doc

  Item = object
    v: int
    l: string
    w: float

  PlainBase = object
    v: int
    l: string

proc value(x: Item): int = x.v
func label(x: Item): string = x.l
proc weight(x: Item): float = x.w
proc get(x: Item): int = x.v
proc put(x: var Item, v: int) = x.v = v
proc code(x: Item): int = x.v + 57
func name(x: Item): string = x.l

proc value(x: PlainBase): int = x.v
func label(x: PlainBase): string = x.l

proc showBase(x: DocumentedBase): string =
  "base:" & $x.value() & ":" & x.label()

proc showDerived(x: DocumentedDerived): string =
  "derived:" & $x.value() & ":" & x.label() & ":" & $x.weight()

proc bumpGeneric[T](x: var DocumentedGeneric[T], nextVal: T): string =
  let prev = x.get()
  x.put(nextVal)
  "generic:" & $prev & ":" & $x.get()

proc showInline(x: TrailingInlineDoc): string =
  "inline:" & $x.code() & ":" & x.name()

proc pickSpecific(x: DocumentedBase): string = "base"
proc pickSpecific(x: DocumentedDerived): string = "derived"

static:
  doAssert Item is DocumentedBase
  doAssert Item is DocumentedDerived
  doAssert Item is DocOnlyDerived
  doAssert Item is DocumentedGeneric[int]
  doAssert Item is TrailingInlineDoc
  doAssert PlainBase is DocumentedBase
  doAssert PlainBase is DocOnlyDerived
  doAssert PlainBase isnot DocumentedDerived
  doAssert DocumentedDerived is DocumentedBase
  doAssert DocOnlyDerived is DocumentedBase
  # A non-inheriting concept with only doc comments must still be rejected.
  doAssert not compiles((
    block:
      type EmptyDocOnly = concept
        ## Only doc comment, no routine requirements.
      discard EmptyDocOnly
  ))

var item = Item(v: 42, l: "ok", w: 1.5)
echo showBase(item)
echo showDerived(item)

var g = Item(v: 10, l: "g", w: 0.0)
echo bumpGeneric(g, 20)

var inl = Item(v: 42, l: "tag", w: 0.0)
echo showInline(inl)

doAssert pickSpecific(PlainBase(v: 1, l: "p")) == "base"
echo "overload:", pickSpecific(item)
