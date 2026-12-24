# Large C jobs launched late in JSON replay

## Reproduction and symptom

On `c948a9c0e63c187420e06ab5d7c7502036ced909`, a clean `nim c --parallelBuild:8 compiler/nim.nim` launched two large C files late in a queue of 223 jobs.
The jobs for `cgen` and `sem` appeared at positions 170 and 193.
Many workers could finish before the last large translation unit completed.

The [focused regression](../../tests/compiler/tjsoncompileorder.nim) asks the codegen child to build a small program through the ordinary compiler driver.
It compares the logged command launches with the generated manifest.
One worker must preserve manifest order. Parallel compilation should prioritize the largest files.
The old parallel path failed this assertion.

## Cause and change

The default `--spawnCodegen:on` path hands a JSON build manifest to the parent.
Only in-process `callCCompiler` scheduled large C files first.
`runJsonBuildInstructions` replayed the list in module order.
Both paths now share the same ordering logic.
The compiler retains the original order for a single worker, keeps progress labels paired with commands and leaves the link inputs unchanged.
An unavailable file size has zero scheduling weight. The compile itself still runs and reports missing inputs.

## Checks and limits

`mise run build tests/compiler/tjsoncompileorder.nim tests/compiler/tcgencopyright.nim tests/avr/tspawncodegencross.nim` produced two identical release stages and passed the smoke and three focused tests.
The new regression checks that serial and parallel links receive identical command lines and the program prints `42`.

On a Ryzen 9 3900X with eight physical cores assigned and GCC 15.3, five alternating trials per compiler used empty caches and built a debug ORC compiler.
The median including `--version` fell from 26.815 to 22.087 seconds.
The interquartile ranges were 0.067 and 0.092 seconds.
Each result also checked a small standard-library application outside the timed interval.
The smaller controls changed by less than one percent.
Progress order can change in verbose output. File size is a heuristic, and the improvement depends on job skew and available workers.
