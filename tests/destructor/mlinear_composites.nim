include mlinear_ticket

type
  Wrap = object
    t: LinearTicket
  Pair = object
    a, b: LinearTicket
  Box = ref object
    t: LinearTicket
  Holder = object
    case hasTicket: bool
    of true: t: LinearTicket
    of false: discard
