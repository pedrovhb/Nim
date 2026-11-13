import std/typetraits
type
  Grid[Rows, Cols: static int; Element] = object
    data: array[Rows, array[Cols, Element]]
proc `[]`(grid: Grid; row, col: int): grid.Element = grid.data[row][col]
proc `[]=`(grid: var Grid; row, col: int; value: grid.Element) = grid.data[row][col] = value

type
  Matrix[Rows, Cols: static int; Element] = concept grid, var writable, type Implementation
    grid[0, 0] is Element
    grid.data.len == Rows
    grid.data[0].len == Cols
    writable[int, int] = Element
    type Transposed = stripGenericParams(Implementation)[Cols, Rows, Element]
    const Cells = Rows * Cols

proc transpose(grid: Matrix): grid.Transposed =
  for row in 0..<grid.Rows:
    for col in 0..<grid.Cols:
      result[col, row] = grid[row, col]
proc describe(grid: Matrix): string =
  $grid.Rows & "x" & $grid.Cols & " cells=" & $grid.Cells
let original = Grid[2, 3, int](data: [[1,2,3],[4,5,6]])
let changed = transpose(original)
echo describe(original)
echo describe(changed)
echo changed.data
static:
  doAssert typeof(changed) is Grid[3, 2, int]
  doAssert Grid[2,3,int] is Matrix[2,3,int]
  doAssert not (Grid[2,3,int] is Matrix[3,2,int])
