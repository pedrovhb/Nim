# Existing upstream work and contribution routing

Checked through the public GitHub API on 2026-11-10. These are verified overlaps or relevant precedents, not a complete duplicate search across all Nim history. Search results alone were not treated as proof of the same cause; the directly relevant issue bodies, PR patches and discussions were read.

| Investigation | Existing upstream item | Verified relation | Recommended next action |
|---|---|---|---|
| NIM-UTF8-001 | [Issue #19333](https://github.com/nim-lang/Nim/issues/19333), open | Exact invalid scalar classes: overlong sequences, surrogates, above U+10FFFF | Link the current reproduction to the existing issue if contributing later |
| NIM-UTF8-001 | [PR #26650](https://github.com/nim-lang/Nim/pull/26650), open and unmerged | Direct fix for #19333; current diff adds E0/ED/F0/F4 continuation bounds and rejects F5+ leaders in the existing validator | Review or supplement this PR instead of submitting a competing implementation |
| NIM-GENERIC-001: invalid ranges | [Issue #16969](https://github.com/nim-lang/Nim/issues/16969), open | Direct match: unchecked static-range values in both procedure parameters and generic types | Bring the current reduced matrix and phase trace to the existing report |
| NIM-GENERIC-001: inference | [Issue #23343](https://github.com/nim-lang/Nim/issues/23343), open | Directly related failure of procedures constrained by a static range, including types parameterized by that range | Reference alongside the range/inference investigation; keep rejection from bounds checking separate |
| NIM-GENERIC-001: type identity | [Issue #26426](https://github.com/nim-lang/Nim/issues/26426), open | Same retained-argument-type pattern with `static int64`: `O[4]` differs from `O[4'i64]`, and inference differs | Discuss canonicalization with this issue rather than treating Positive as a one-off special case |
| NIM-ASYNC-001: initial callback replacement | [PR #19658](https://github.com/nim-lang/Nim/pull/19658), closed **unmerged** | Exact previous `callback=` to `addCallback` proposal, with substantive compatibility disagreement | Cite the discussion and settle additive-API versus behavior-change strategy before another patch |
| NIM-ASYNC-001: deadline cleanup | [PR #25567](https://github.com/nim-lang/Nim/pull/25567), merged 2026-03-01 | Added clearing of the losing side's callbacks to reduce retained closures/futures | Treat selective observer cleanup and retention as a focused follow-up; do not simply undo cleanup |
| `generic-constructor` / concept background | [#5650](https://github.com/nim-lang/Nim/issues/5650), open; [#16835](https://github.com/nim-lang/Nim/issues/16835), closed | Historical Functor example uses a **named** `genericHead` result, whereas the new reduction fails inline and its named-head control succeeds | Useful language/history context, not an established duplicate of the inline callee failure |
| Generic type constructor context | [#10143](https://github.com/nim-lang/Nim/issues/10143), open | Adjacent genericHead/stripGenericParams internal-error report | Compare its exact reduction before claiming common cause |

## Why the overlap findings change prioritization

The UTF-8 fix is already being worked on. The current PR contains the three original invalid classes and additional valid/invalid boundaries. Its verification narrative belongs to its author; our report does not claim to have run that author's generated 208,530-vector corpus. We ran our own baseline/current boundary matrix and inspected the PR patch. The helpful contribution would be independent review, a genuinely missing regression, or evidence about compatibility/callers.

The static-range issue is also already reported. What this investigation adds is current source grounding, valid-range controls, the connection to retained static argument types, and a recommendation to separate bounds validation from type canonicalization. It should not be advertised as a newly discovered issue solely because the original guide used Positive instead of a custom range.

Timeout preservation has an unusually important policy history. In #19658, some reviewers treated callback preservation as changing which operations run, with implications for sockets, files and locks; another reviewer disputed preserving buggy behavior. Araq emphasized that runtime changes differ from compile-time rejection. #25567 later addressed a separate retention concern by adding broad cleanup. An eventual proposal needs to account for both histories. “Replace assignment with addCallback” is an incomplete fix and repeats an already debated proposal.

## Search limitations

Queries covered `withTimeout`, `validateUtf8`, `sizeof concept`, `static`/`range` titles, `static[Positive]`, `setGlobalValue`, `genericHead`, channel cleanup and selected Nimble local/offline terms. GitHub punctuation/tokenization produced broad or unhelpful results for several phrases, and searches were bounded to a small result page. Zero results do not establish novelty. Before opening another issue or PR, search using the final reduced behavior, relevant source symbol and any test/issue references found during implementation.

Nimble findings belong in [nim-lang/nimble](https://github.com/nim-lang/nimble), at an explicitly retested contribution baseline. This round used the canonical pinned Nimble checkout for source and execution; it did not create another clone or update that checkout.

## Retrieval records

- [review-evidence.json](review-evidence.json): selected public review evidence with retrieval metadata and paraphrases.
- `.build/recent_review_comments.json`: the 100-comment line-review sample.
- `.build/issue_searches.json`: query strings, result counts and retrieved items.
- `.build/current_overlaps.json`: UTF-8 PR diff/discussion and static-int64 issue.
- `.build/async_static_overlaps.json`: static-range/inference reports and both timeout PRs, patches and discussion.
- `.build/related_issue_details.json`: historical concept issue bodies and discussion.

The raw retrieval files are investigation intermediates. This report and the selected evidence JSON preserve the actionable conclusions, source URLs and boundaries in versionable form. No public issue, comment, review or PR was created.

