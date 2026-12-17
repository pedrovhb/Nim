discard """
  cmd: "nim $options --errorMax:0 --hints:off $file"
  matrix: "c; check; c --mm:refc; check --mm:refc"
"""

include mlinear_composites

type Child = ref object of RootObj
  t: LinearTicket

proc dropBox() =
  var b = Box(t: LinearTicket()) #[tt.Error
             ^ cannot allocate <Box> because '=destroy' is unavailable for the referenced value; LinearTicket must be redeemed]#

proc eraseType() =
  var b: RootRef = Child(t: LinearTicket()) #[tt.Error
                        ^ cannot allocate <Child> because '=destroy' is unavailable for the referenced value; LinearTicket must be redeemed]#

proc newBox() =
  var b: Box
  new(b) #[tt.Error
     ^ cannot allocate <Box> because '=destroy' is unavailable for the referenced value; LinearTicket must be redeemed]#

dropBox()
eraseType()
newBox()
