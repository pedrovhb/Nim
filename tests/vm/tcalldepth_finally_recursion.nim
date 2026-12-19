proc bomb() =
  try:
    raise newException(ValueError, "boom")
  finally:
    bomb() #[tt.Error
        ^ maximum call depth for the VM exceeded; if you are sure this is not a bug in your code, compile with `--maxCallDepthVM:number` (current value: 2000)]#

static:
  bomb()
