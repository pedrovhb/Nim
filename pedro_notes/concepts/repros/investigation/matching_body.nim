type Reader = object
proc read(x: Reader; index: int): int = index
proc read(x: Reader; index: SomeInteger): string = $index
type
  StringReader = concept
    proc read(x: Self; index: int): string
  StringExpression = concept x
    x.read(0) is string
proc consume(x: StringReader): string = x.read(0)
static:
  echo "declaration: ", Reader is StringReader
  echo "expression: ", Reader is StringExpression
  echo "body compiles: ", compiles(consume(Reader()))
when defined(forceBody):
  echo consume(Reader())
