discard """
  output: '''
1
2
3
4
5
6
7
8
a
9
'''
"""

# Column-0 semicolon terminates indented suites, nested blocks, single-line
# suites, sections, routines, and macro postExprBlocks cleanly.

if true:
  echo 1
;

if true:
  if true:
    echo 2
;

if true: echo 3
;

if true: discard; echo 4
;

var
  x = 5
;
echo x;

proc emitSix() =
  echo 6
;
emitSix();

case 1:
of 1:
  echo 7
else:
  discard
;

try:
  echo 8
except CatchableError:
  echo -1
;

type E = enum a, b;
echo E.a;

template runBlock(body: untyped) =
  body
;

runBlock:
  echo 9
;
