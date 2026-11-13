type
  Matrix[Rows, Cols: static int; Element] = object
    values: array[Rows, array[Cols, Element]]
  Square = concept value
    value.values.len == value.values[0].len
  FloatCells = concept value
    value.values[0][0] is SomeFloat
  Small = concept value
    sizeof(value) <= 32
static:
  echo "square: ", Matrix[2, 2, float] is Square, " / ", Matrix[2, 3, float] is Square
  echo "float cells: ", Matrix[2, 2, float] is FloatCells, " / ", Matrix[2, 2, int] is FloatCells
  echo "small: ", Matrix[2, 2, float] is Small, " / ", Matrix[3, 3, float] is Small

static: echo sizeof(Matrix[3,3,float])
