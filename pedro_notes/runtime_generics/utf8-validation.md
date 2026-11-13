# NIM-UTF8-001: byte-shape checks miss Unicode scalar restrictions

## Result and expanded coverage

Both revisions reproduce the original three invalid sequences. The expanded
[`repros/utf8_boundaries.nim`](repros/utf8_boundaries.nim) checks both the `string`
and `openArray[char]` overloads. Their results agree.

| Input class | Current result | Required validity |
| --- | --- | --- |
| ASCII, including NUL; valid multibyte boundaries | `-1` | Valid |
| C0 80, a two-byte overlong encoding | `0` | Invalid |
| E0 9F BF, a three-byte overlong encoding | `-1` | Invalid |
| ED A0 80 through ED BF BF, surrogate encodings | `-1` | Invalid |
| F0 8F BF BF, a four-byte overlong encoding | `-1` | Invalid |
| F4 90 80 80, above U+10FFFF | `-1` | Invalid |
| F5 80 80 80 and F7 BF BF BF | `-1` | Invalid |
| A five-byte sequence, stray continuation, truncated or broken sequence | Nonnegative sequence-start index | Invalid |

Valid controls include U+0080, U+07FF, U+0800, U+D7FF, U+E000, U+FFFF,
U+10000 and U+10FFFF. Noncharacters such as U+FFFF are still valid scalar
encodings; validation must not confuse textual assignment/usefulness with
well-formed UTF-8. A prefixed surrogate sequence is still incorrectly accepted,
while a prefixed malformed continuation reports the sequence-start index.

Run the common command from [README](README.md) with `repros/utf8_boundaries.nim`.

## Contract and source cause

[RFC 3629 sections 3–4](https://www.rfc-editor.org/rfc/rfc3629.html#section-4)
defines the one-to-four-byte encoding and excludes surrogate code points,
overlong encodings and values above U+10FFFF. In byte terms, the first
continuation byte has special limits after E0, ED, F0 and F4; F5–FF cannot
begin a valid sequence. This supplies an external contract rather than an
expectation derived from another implementation.

In the current
[`lib/pure/unicode.nim`, `validateUtf8(openArray[char])`](https://github.com/nim-lang/Nim/blob/a6e1c7df17ff3b853f64fbf33a51bb39c5ff63ac/lib/pure/unicode.nim),
the two-byte branch explicitly excludes C0/C1. The three-byte branch checks only
length and continuation-byte shape. The four-byte branch likewise checks only
length and continuation-byte shape, and its lead-bit test accepts F0–F7. Missing
scalar restrictions account directly for each newly confirmed class. The
`string` overload delegates to the open-array overload, so one core correction
would cover both. This code is identical in the two source revisions.

## Fix scope and behavior changes

This is a mechanical validation defect with a small implementation scope. A
focused fix can enforce the exceptional first-continuation bounds and maximum
leading byte before accepting the existing three/four-byte branches. It does
not require Unicode character tables, normalization, grapheme segmentation or
allocation. A decoded-scalar check is another possible implementation, but must
preserve the same boundary and byte-index behavior.

Correctness points for that work:

- Preserve empty input, ASCII and the valid boundary sequences on both sides of
  every exceptional range. Do not reject noncharacters or unassigned scalars.
- Establish sufficient remaining length before reading any continuation byte.
- Preserve the existing convention of returning the malformed sequence's
  starting byte index. Existing malformed-continuation controls return the
  leader's index, not the exact later byte which violates the shape.
- Keep `string` and sliced open-array behavior identical. Add prefix/suffix
  cases so a fix cannot accidentally return a scalar index or an offset relative
  to the wrong view.
- The module also contains historically permissive `Rune` encoders/decoders,
  including branches outside modern UTF-8's scalar range. Do not assume every
  conversion routine must be redesigned in this validation fix; their contracts
  need a separate discussion.

The change is intentionally observable for callers using the validator as a
gate. A repository search finds `lib/pure/marshal.nim` using `validateUtf8` to
choose a JSON-string representation versus a numeric-byte array, and
`lib/pure/strformat.nim` using it to choose rune length versus byte length. Those
are concrete in-tree behavior changes to check. This report does not claim a
demonstrated exploit in either caller.

## Existing upstream work and recommended contribution

The duplicate check found an exact existing issue,
[#19333, “validateUtf8 allows invalid byte sequences”](https://github.com/nim-lang/Nim/issues/19333),
and open, unmerged PR
[#26650, “std/unicode: make validateUtf8 reject invalid sequences per RFC 3629”](https://github.com/nim-lang/Nim/pull/26650).
Their status and PR contents were checked on 2026-11-10 through GitHub's API;
the coordinator preserved the data in
`../upstream/.build/current_overlaps.json`. This report reproduced the defect in
the requested checkout; it did not apply or execute that PR's patch.

The current PR already adds the exceptional first-continuation bounds and
F5-and-above rejection to the existing branches. Its description reports tests
in `tests/stdlib/tunicode.nim`, comparison against Python's decoder and checks of
the in-tree callers. Those are the author's reported checks, separate from our
recorded execution matrix.

The appropriate next contribution is review or additional coverage on #26650,
not a competing bug report or duplicate implementation. Compare the existing
tests against the two-overload, sliced-array, prefix/truncation and noncharacter
boundary coverage here. C, JS and compile-time execution would guard portability;
only C on Linux was exercised in this investigation.

This PR also gives directly relevant maintainer feedback: in
[Araq's review discussion](https://github.com/nim-lang/Nim/pull/26650#issuecomment-6686987974),
the maintainer asked for preserving and correcting the existing algorithm rather
than rewriting it, with performance as the stated concern. Keep changes to
`Rune`, encoders, normalization and unrelated Unicode APIs separate.
