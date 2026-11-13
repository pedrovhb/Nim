## RFC 3629 scalar and structural boundary probes; expected is sequence-start index.
import std/unicode

for (label, sample, expected) in [
    ("empty", "", -1),
    ("ASCII", "a\x00\x7f", -1),
    ("U+0080", "\xc2\x80", -1),
    ("U+07FF", "\xdf\xbf", -1),
    ("U+0800", "\xe0\xa0\x80", -1),
    ("U+D7FF", "\xed\x9f\xbf", -1),
    ("U+E000", "\xee\x80\x80", -1),
    ("U+FFFF noncharacter", "\xef\xbf\xbf", -1),
    ("U+10000", "\xf0\x90\x80\x80", -1),
    ("U+10FFFF noncharacter", "\xf4\x8f\xbf\xbf", -1),
    ("overlong 2", "\xc0\x80", 0),
    ("overlong 3", "\xe0\x9f\xbf", 0),
    ("surrogate start", "\xed\xa0\x80", 0),
    ("surrogate end", "\xed\xbf\xbf", 0),
    ("overlong 4", "\xf0\x8f\xbf\xbf", 0),
    ("above max", "\xf4\x90\x80\x80", 0),
    ("F5 leader", "\xf5\x80\x80\x80", 0),
    ("F7 leader", "\xf7\xbf\xbf\xbf", 0),
    ("five bytes", "\xf8\x88\x80\x80\x80", 0),
    ("stray continuation", "a\x80", 1),
    ("truncated 3", "a\xe0\xa0", 1),
    ("bad continuation", "a\xe0\x41\x80", 1),
    ("prefixed surrogate", "ab\xed\xa0\x80", 2)]:
  let actual = validateUtf8(sample)
  let arrayActual = validateUtf8(sample.toOpenArray(0, sample.high))
  echo label, ": string=", actual, " openArray=", arrayActual, " expected=", expected
