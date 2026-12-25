import std/math

proc c_abs(x: cint): cint {.importc: "abs", header: "<stdlib.h>".}
proc c_strlen(s: cstring): csize_t {.importc: "strlen", header: "<string.h>".}

echo "c_abs=", c_abs(-123)
echo "c_strlen=", int(c_strlen("cranelift"))
echo "sqrt=", int(round(sqrt(144.0)))
echo "sin_cos=", int(round(sin(0.0) * 100.0)), " ", int(round(cos(0.0) * 100.0))
echo "pow=", int(round(pow(2.0, 10.0)))
