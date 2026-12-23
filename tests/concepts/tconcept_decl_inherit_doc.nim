discard """
  action: "run"
  targets: "c js"
"""

# Regression tests for new-styled concept inheritance (`concept of A, B`)
# and doc-comment / empty-statement stripping inside declaration concepts.

block: # doc comments in body + single/multiple inheritance + empty & doc-only bodies
  type
    HasId = concept
      ## Leading doc comment
      proc id(x: Self): int
      ## Trailing doc comment

    HasName = concept
      ## Name doc
      proc name(x: Self): string

    Combined = concept of HasId, HasName

    CombinedDoc = concept of HasId, HasName
      ## Doc-only body with inherited requirements

    RichEntity = concept of Combined
      ## Doc before extra requirement
      proc active(x: Self): bool
      ## Doc after extra requirement

    Item = object
      idVal: int
      nameVal: string
      isActive: bool

    PartialItem = object
      idVal: int

  proc id(x: Item): int = x.idVal
  proc name(x: Item): string = x.nameVal
  proc active(x: Item): bool = x.isActive
  proc id(x: PartialItem): int = x.idVal

  static:
    doAssert Item is HasId
    doAssert Item is HasName
    doAssert Item is Combined
    doAssert Item is CombinedDoc
    doAssert Item is RichEntity
    doAssert PartialItem is HasId
    doAssert PartialItem isnot Combined
    doAssert PartialItem isnot RichEntity

    # Concept-to-concept subset relations work even with doc comments present
    doAssert Combined is HasId
    doAssert Combined is HasName
    doAssert CombinedDoc is Combined
    doAssert Combined is CombinedDoc
    doAssert RichEntity is HasId
    doAssert RichEntity is Combined
    doAssert HasId isnot Combined
    doAssert Combined isnot RichEntity

  proc describe(x: HasId): string = "id:" & $x.id
  proc describe(x: Combined): string = "comb:" & $x.id & ":" & x.name
  proc describe(x: RichEntity): string = "rich:" & $x.id & ":" & x.name & ":" & $x.active

  let it = Item(idVal: 7, nameVal: "widget", isActive: true)
  let pt = PartialItem(idVal: 3)
  doAssert describe(pt) == "id:3"
  doAssert describe(it) == "rich:7:widget:true"

  proc summarizeComb(x: Combined): string = x.name & "#" & $x.id
  doAssert summarizeComb(it) == "widget#7"

block: # diamond inheritance + Self preservation + generic procs inside generic context
  type
    Cloneable = concept
      ## Base cloneable
      proc clone(x: Self): Self

    Readable = concept of Cloneable
      proc readVal(x: Self): int

    Writable = concept of Cloneable
      proc writeVal(x: var Self; v: int)

    ReadWrite = concept of Readable, Writable
      ## Diamond over Cloneable
      proc tag(x: Self): string

    Box = object
      v: int
      t: string

  proc clone(x: Box): Box = Box(v: x.v, t: x.t)
  proc readVal(x: Box): int = x.v
  proc writeVal(x: var Box; v: int) = x.v = v
  proc tag(x: Box): string = x.t

  static:
    doAssert Box is Cloneable
    doAssert Box is Readable
    doAssert Box is Writable
    doAssert Box is ReadWrite
    doAssert ReadWrite is Cloneable
    doAssert ReadWrite is Readable
    doAssert ReadWrite is Writable
    doAssert Readable isnot ReadWrite

  proc bumpAndTag[T: ReadWrite](x: var T): string =
    var copyX = x.clone()
    copyX.writeVal(x.readVal() + 1)
    copyX.tag() & ":" & $copyX.readVal()

  var b = Box(v: 10, t: "ok")
  doAssert bumpAndTag(b) == "ok:11"

block: # generic concept inheritance (instantiated + forwarded generic params)
  type
    Source[T] = concept
      ## Generic source
      proc pull(x: Self): T

    Sink[T] = concept
      proc push(x: var Self; v: T)

    IntSource = concept of Source[int]
      ## Concrete specialization
      proc peek(x: Self): int

    Channel[U] = concept of Source[U], Sink[U]
      proc label(x: Self): string

    Mid[A] = concept of Source[A]
      proc count(x: Self): int

    SeqSource[B] = concept of Mid[seq[B]]
      proc resetSeq(x: var Self)

    IntPipe = object
      data: int
      lbl: string

    SeqPipe[T] = object
      items: seq[T]

  proc pull(x: IntPipe): int = x.data
  proc peek(x: IntPipe): int = x.data
  proc push(x: var IntPipe; v: int) = x.data = v
  proc label(x: IntPipe): string = x.lbl

  proc pull[T](x: SeqPipe[T]): seq[T] = x.items
  proc count[T](x: SeqPipe[T]): int = x.items.len
  proc resetSeq[T](x: var SeqPipe[T]) = x.items.setLen(0)

  static:
    doAssert IntPipe is Source[int]
    doAssert IntPipe isnot Source[string]
    doAssert IntPipe is IntSource
    doAssert IntPipe is Channel[int]
    doAssert IntPipe isnot Channel[string]
    doAssert IntSource is Source[int]
    doAssert Channel[int] is Source[int]
    doAssert Channel[int] is Sink[int]

    doAssert SeqPipe[string] is SeqSource[string]
    doAssert SeqPipe[string] is Mid[seq[string]]
    doAssert SeqPipe[string] isnot SeqSource[int]

  proc readAndLabel[U](c: Channel[U]): (U, string) =
    (c.pull(), c.label())

  let ip = IntPipe(data: 42, lbl: "chan")
  doAssert readAndLabel(ip) == (42, "chan")

  var sp = SeqPipe[int](items: @[1, 2, 3])
  proc drain[B](s: var SeqSource[B]): int =
    result = s.count() + s.pull().len
    s.resetSeq()
  doAssert drain(sp) == 6
  doAssert sp.items.len == 0

block: # forward-ordered inheritance in the same type section (including 3-level & generic)
  type
    LeafFwd = concept of MidFwd, ExtraFwd
      ## Forward multi-parent doc
      proc leafOp(x: Self): int

    MidFwd = concept of RootFwd
      proc midOp(x: Self): string

    IntGenFwd = concept of GenRootFwd[int]
      proc genExtra(x: Self): bool

    RootFwd = concept
      proc rootOp(x: Self): int

    ExtraFwd = concept
      proc extraOp(x: Self): int

    GenRootFwd[T] = concept
      proc genGet(x: Self): T

    FwdImpl = object
      n: int

  proc rootOp(x: FwdImpl): int = x.n
  proc midOp(x: FwdImpl): string = $x.n
  proc extraOp(x: FwdImpl): int = x.n * 2
  proc leafOp(x: FwdImpl): int = x.n * 3
  proc genGet(x: FwdImpl): int = x.n
  proc genExtra(x: FwdImpl): bool = x.n > 0

  static:
    doAssert FwdImpl is LeafFwd
    doAssert FwdImpl is MidFwd
    doAssert FwdImpl is RootFwd
    doAssert FwdImpl is ExtraFwd
    doAssert FwdImpl is IntGenFwd
    doAssert LeafFwd is RootFwd
    doAssert LeafFwd is MidFwd
    doAssert LeafFwd is ExtraFwd
    doAssert IntGenFwd is GenRootFwd[int]

  proc useFwd(x: LeafFwd): string =
    x.midOp() & ":" & $(x.rootOp() + x.extraOp() + x.leafOp())

  doAssert useFwd(FwdImpl(n: 4)) == "4:24"

block: # invalid inheritance and empty-body cases are rejected cleanly
  static:
    doAssert not compiles(block:
      type BadNonConcept = concept of int)

    doAssert not compiles(block:
      type
        OldC = concept x
          x.len is int
        BadFromOld = concept of OldC)

    doAssert not compiles(block:
      type
        GenC[T] = concept
          proc get(x: Self): T
        BadUninst = concept of GenC)

    doAssert not compiles(block:
      type SelfCycle = concept of SelfCycle
        proc f(x: Self))

    doAssert not compiles(block:
      type
        CycleA = concept of CycleB
          proc a(x: Self)
        CycleB = concept of CycleA
          proc b(x: Self))

    doAssert not compiles(block:
      type DocOnlyEmpty = concept
        ## No routines here
      )
