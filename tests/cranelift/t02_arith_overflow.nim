proc testInts() =
  var a: int8 = -42
  var b: int16 = 1234
  var c: int32 = -100000
  var d: int64 = 1_000_000_000_000'i64
  var ua: uint8 = 250'u8
  var ub: uint16 = 60000'u16
  var uc: uint32 = 3_000_000_000'u32
  var ud: uint64 = 10_000_000_000_000'u64
  echo "i:", int(a) + int(b), " ", c div 7, " ", c mod 7, " ", d div 3
  echo "u:", uint64(ua) + uint64(ub), " ", uc div 1000'u32, " ", ud mod 97'u64
  echo "bit:", (0xFF00 and 0x0FF0), " ", (0xAA or 0x55), " ", (0xFF xor 0x0F), " ", (1 shl 10), " ", (1024 shr 3)

proc testFloats() =
  var f1: float32 = 3.5'f32
  var f2: float32 = 1.25'f32
  var d1: float64 = 10.5
  var d2: float64 = 2.5
  echo "f32:", int((f1 + f2) * 4.0'f32), " ", int((f1 - f2) * 4.0'f32)
  echo "f64:", int((d1 / d2) * 10.0), " ", d1 > d2, " ", d1 < d2, " ", d1 == 10.5

testInts()
testFloats()
