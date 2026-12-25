import std/[strutils, algorithm, sequtils, tables]

let words = "delta,alpha,charlie,bravo,alpha".split(",")
var sortedWords = words.sorted()
echo "sorted=", sortedWords.join("|")
echo "upper=", "hello_nim".toUpperAscii()

let nums = @[5, 2, 9, 1, 7, 3]
let evens = nums.mapIt(it * 2).filterIt(it > 6)
echo "evens=", evens.join(",")

var counts = initCountTable[string]()
for w in words:
  counts.inc(w)
echo "alpha=", counts["alpha"], " bravo=", counts["bravo"], " len=", counts.len

var tbl = initTable[string, int]()
tbl["one"] = 1
tbl["two"] = 2
tbl["three"] = 3
echo "tbl=", tbl["one"] + tbl["two"] + tbl["three"], " hasTwo=", tbl.hasKey("two")
