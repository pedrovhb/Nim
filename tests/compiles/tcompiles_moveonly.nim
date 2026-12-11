discard """
  output: "ok"
"""

type
  Token = object
    active: bool
  Wrap[T] = object
    val: T
  DistToken = distinct Token

proc `=copy`(dst: var Token, src: Token) {.error: "Token is move-only".}
proc `=copy`(dst: var DistToken, src: DistToken) {.error: "DistToken is move-only".}

proc consume(t: sink Token) =
  discard t.active

proc consumeWrap[T](w: sink Wrap[T]) =
  discard w.val

proc consumeDist(d: sink DistToken) =
  discard Token(d).active

proc isCopyable[T](): bool =
  compiles((proc(x: T) =
    let y = x
    discard x
    discard y
  ))

proc isCopyableArg[T](x: T): bool =
  compiles((let y = x; discard x; discard y))

var gTok = Token(active: true)

static:
  doAssert isCopyable[int]()
  doAssert isCopyable[string]()
  doAssert isCopyable[Wrap[int]]()
  doAssert not isCopyable[Token]()
  doAssert not isCopyable[Wrap[Token]]()
  doAssert not isCopyable[DistToken]()

  # Top-level anonymous proc with closure capture of move-only local
  doAssert not compiles((proc() =
    var loc = Token(active: true)
    let fn = proc(): bool = loc.active
    consume(loc)
    discard fn()
  ))

  # Global cannot be moved implicitly, but explicit move(...) compiles
  doAssert not compiles((proc() = consume(gTok)))
  doAssert compiles((proc() = consume(move(gTok))))

proc main() =
  var t = Token(active: true)
  var w = Wrap[Token](val: Token(active: true))
  var d = DistToken(Token(active: true))
  var s = "hello"

  doAssert not isCopyableArg(t)
  doAssert not isCopyableArg(w)
  doAssert not isCopyableArg(d)
  doAssert isCopyableArg(s)

  # Direct expressions in proc scope
  doAssert not compiles((
    var a = Token(active: true)
    consume(a)
    consume(a)
  ))
  doAssert compiles((
    var a = Token(active: true)
    consume(a)
  ))

  # Closure capture inside nested anonymous proc within proc scope
  doAssert not compiles((proc() =
    var loc = Token(active: true)
    let fn = proc(): bool = loc.active
    consume(loc)
    discard fn()
  ))

  # ensureMove violations on copyable types
  doAssert not compiles((
    var a = "hello"
    a.add "!"
    let b = ensureMove(a)
    discard a
    discard b
  ))
  doAssert compiles((
    var a = "hello"
    a.add "!"
    let b = ensureMove(a)
    discard b
  ))

  # Ensure surrounding values remain usable after compiles() checks
  consume(t)
  consumeWrap(w)
  consumeDist(d)
  consume(move(gTok))
  echo "ok"

main()
