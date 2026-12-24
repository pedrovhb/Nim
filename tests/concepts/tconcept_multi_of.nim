discard """
  action: "run"
  targets: "c js"
"""

import std/options

# Comprehensive tests for multiple-concept composition (`concept of A, B`),
# multi-line inheritance lists, pragmas before `of`, multi-level generic
# concept composition, and generic concept-to-concept subtype checking.

block: # Tabular + TimeSeries -> TabularSeries (with and without extra body)
  type
    Tabular = concept
      proc numRows(x: Self): int
      proc colNames(x: Self): seq[string]

    TimeSeries = concept
      proc timestampAt(x: Self; idx: int): float64

    TabularSeries = concept of Tabular, TimeSeries

    AnnotatedSeries = concept of
      Tabular,
      TimeSeries
      proc seriesTitle(x: Self): string

    ExplainedSeries = concept {.explain.} of Tabular, TimeSeries
      proc summaryTag(x: Self): string

    MetricFrame = object
      title: string
      cols: seq[string]
      ts: seq[float64]

    PlainTable = object
      cols: seq[string]
      rows: int

    PlainSeries = object
      ts: seq[float64]

  proc numRows(x: MetricFrame): int = x.ts.len
  proc colNames(x: MetricFrame): seq[string] = x.cols
  proc timestampAt(x: MetricFrame; idx: int): float64 = x.ts[idx]
  proc seriesTitle(x: MetricFrame): string = x.title
  proc summaryTag(x: MetricFrame): string = x.title & "(" & $x.ts.len & ")"

  proc numRows(x: PlainTable): int = x.rows
  proc colNames(x: PlainTable): seq[string] = x.cols

  proc timestampAt(x: PlainSeries; idx: int): float64 = x.ts[idx]

  static:
    doAssert MetricFrame is Tabular
    doAssert MetricFrame is TimeSeries
    doAssert MetricFrame is TabularSeries
    doAssert MetricFrame is AnnotatedSeries
    doAssert MetricFrame is ExplainedSeries

    doAssert PlainTable is Tabular
    doAssert PlainTable isnot TimeSeries
    doAssert PlainTable isnot TabularSeries
    doAssert PlainTable isnot AnnotatedSeries

    doAssert PlainSeries is TimeSeries
    doAssert PlainSeries isnot Tabular
    doAssert PlainSeries isnot TabularSeries

    # Concept-to-concept refinement relationships
    doAssert TabularSeries is Tabular
    doAssert TabularSeries is TimeSeries
    doAssert AnnotatedSeries is TabularSeries
    doAssert AnnotatedSeries is Tabular
    doAssert AnnotatedSeries is TimeSeries
    doAssert ExplainedSeries is TabularSeries
    doAssert Tabular isnot TabularSeries
    doAssert TimeSeries isnot TabularSeries

  # Overload specificity: TabularSeries beats Tabular & TimeSeries; AnnotatedSeries beats TabularSeries
  proc describe(x: Tabular): string = "tabular:" & $x.numRows()
  proc describe(x: TimeSeries): string = "ts:" & $x.timestampAt(0)
  proc describe(x: TabularSeries): string = "tabseries:" & $x.numRows() & "@" & $x.timestampAt(0)
  proc describe(x: AnnotatedSeries): string = "annotated:" & x.seriesTitle()

  let mf = MetricFrame(title: "loss", cols: @["t", "v"], ts: @[1.0, 2.0])
  let pt = PlainTable(cols: @["a"], rows: 5)
  let ps = PlainSeries(ts: @[9.5])

  doAssert describe(pt) == "tabular:5"
  doAssert describe(ps) == "ts:9.5"
  doAssert describe(mf) == "annotated:loss"

  proc onlyTabularSeries(x: TabularSeries): float64 =
    float64(x.numRows()) + x.timestampAt(0)

  doAssert onlyTabularSeries(mf) == 3.0
  static:
    doAssert not compiles(onlyTabularSeries(pt))
    doAssert not compiles(onlyTabularSeries(ps))

block: # Generic multi-concept composition + generic concept-to-concept type discrimination
  type
    Source[T] = concept
      proc pull(x: Self): T

    Sink[T] = concept
      proc push(x: var Self; v: T)

    Channel[U] = concept of Source[U], Sink[U]
      proc chanName(x: Self): string

    BiTyped[R, T] = concept of Source[R], Sink[T]

    Level1[A] = concept
      proc fetch(x: Self): A

    Level2[B] = concept of Level1[Option[B]]
      proc hasValue(x: Self): bool

    Level3[C] = concept of Level2[seq[C]]
      proc resetAll(x: var Self)

    DeepStore[T] = object
      items: seq[T]

  proc fetch[T](x: DeepStore[T]): Option[seq[T]] =
    if x.items.len > 0: some(x.items) else: none(seq[T])
  proc hasValue[T](x: DeepStore[T]): bool = x.items.len > 0
  proc resetAll[T](x: var DeepStore[T]) = x.items.setLen(0)

  static:
    # Generic concept-to-concept matching MUST respect concrete generic arguments!
    doAssert Channel[int] is Source[int]
    doAssert Channel[int] is Sink[int]
    doAssert Channel[int] is Channel[int]
    doAssert Channel[int] isnot Source[string]
    doAssert Channel[int] isnot Sink[string]
    doAssert Channel[int] isnot Channel[string]

    doAssert BiTyped[int, string] is Source[int]
    doAssert BiTyped[int, string] is Sink[string]
    doAssert BiTyped[int, string] isnot Source[string]
    doAssert BiTyped[int, string] isnot Sink[int]

    # 3-level generic concept inheritance chain
    doAssert DeepStore[int] is Level3[int]
    doAssert DeepStore[int] is Level2[seq[int]]
    doAssert DeepStore[int] is Level1[Option[seq[int]]]
    doAssert DeepStore[int] isnot Level3[string]
    doAssert Level3[int] is Level2[seq[int]]
    doAssert Level3[int] is Level1[Option[seq[int]]]
    doAssert Level3[int] isnot Level1[Option[seq[string]]]

  var ds = DeepStore[int](items: @[10, 20, 30])
  proc consumeDeep[C](s: var Level3[C]): int =
    if s.hasValue():
      let opt = s.fetch()
      result = opt.get().len
      s.resetAll()
  doAssert consumeDeep(ds) == 3
  doAssert not ds.hasValue()
