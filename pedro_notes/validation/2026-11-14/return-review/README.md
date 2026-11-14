# Independent ownership review, 2026-11-14

This directory preserves the independent review controls used while separating
the explicit-return and false-first-write defects.

`custom_sink.nim` uses a move-only resource with real native allocation and a
user-defined sink hook. It checks replacement of an existing result, moving a
local replacement, transfer through an aggregate whose string field reads the
old result, `move(result)`, and return from a sink parameter. All nine resources
must be released exactly once, and the overriding sink must actually run on an
owned replacement. The baseline fails the first old-resource release assertion;
the return-only candidate passes under both ARC and ORC.

`custom-sink-results.json` records the initial compiler invocations. Because the
two binaries discovered configuration from different installation locations,
the comparison was repeated with explicit configuration flags.
`normalized-results.json` is that normalized receipt: user, project, parent,
and system configuration were disabled, `--lib` was explicit, and threads and
exception mode were identical. These small fixtures use no bare standard-library
imports that depend on the system configuration's extra search paths.

`conditional_assignment.nim` showed that removing the explicit-return shortcut
did not repair first-write inference after conditional initialization. It counts
four old/replacement pairs across local, result, explicit-return, and aggregate
field assignments. Both original compilers destroyed only the replacements.
That source is part of the separate first-write correction; its isolated
baseline and passing final receipts are indexed in
`../conditional-first-write/README.md`.

The return review made no additional production change. It identified two
separate cases for their owners to repair: possible initialization lost at
control-flow merges or address escapes, and cleanup of owned constructor fields
when later field evaluation throws. Non-throwing custom-sink results here do not
certify the constructor exception path.
