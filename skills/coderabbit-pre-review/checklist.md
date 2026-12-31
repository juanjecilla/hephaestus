# Pre-review checklist

For the agent that wrote the diff, after `bin/prereview` passes and before the push. Work through every item
against your own diff; fix what fails in the same push. The groups are the kinds of finding that sent PRs back for
another review round most often, in a study of about 1,100 review findings over 130 PRs. The why after each
item is what that study saw.

## Docs and claims (the largest group: about one finding in six)

1. For every sentence you added or changed in a `.md` file, point to the line of code or test that makes it true; why: doc claims with nothing behind them were the single most common finding, and each fix exposed the next sentence.
2. Remove or qualify every *always*, *never*, *only*, *every* that no test pins; why: absolute claims were the ones reviewers disproved with a counter-example.
3. For each behaviour you changed in code, grep the docs, the agent instructions and the ADRs for it and update them; why: a doc that describes the old behaviour is raised in the round after the code fix, not with it.
4. Re-read each doc line that `prereview`'s `docs-drift` warning names, and fix or keep it on purpose; why: renamed identifiers left docs pointing at names that no longer exist.

## State, retries and restarts

5. For each state flag, cached error, owed set or collector you touched, list the paths that must reset it (success, failure, retry, restart, cancellation, process death) and check each one does; why: a retry that left the old error visible, or a restart that did not re-subscribe, came back round after round.
6. Make work that must happen after a commit (refresh, acknowledgement, cleanup) safe under the caller's cancellation; why: cancelled callers skipped post-commit steps and left state half-applied.
7. Check whether a write queued before an erase or reset can land after it; why: queued writes crossing a "delete everything" fence resurrected data the user had just removed.
8. Before any approve, merge, dismiss or push in tooling, re-read the live head, base and draft/closed state right before acting; why: tooling that acted on a state read minutes earlier raced with humans and other bots.

## Tests

9. For each new test, name the line of production code whose deletion makes it fail; if there is none, strengthen it; why: assertions that could not fail were rewritten several rounds running on the same PR.
10. Check that no fixture already forces the asserted result; why: a fixture that set the expected value made the test pass whatever the code did.
11. Make the test exercise the second page, the second item or the second call, not only the first; why: first-page-only tests let pagination and loop bugs through.
12. Keep a test double in step with the real thing it stands in for (schema, triggers, status codes); why: fakes that drifted from the real backend passed tests the real system would fail.

## Sibling sites

13. When fixing a finding, grep for every other site of the same pattern (other platforms, the restore path, the applier, SQL, twin implementations) and fix them all in the same push; why: fixing one site per round turned a single finding into a family of rounds.

## Tooling failure modes

14. Read git paths with `-z` (NUL-separated) and pass them as literals, never through the shell unquoted; why: quoting, spaces, renames, symlinks and submodules produced the densest run of findings in release tooling.
15. Read every list endpoint with pagination; why: first-page reads missed items silently once a PR passed 30 comments, files or runs.
16. Make a failed read look different from an empty answer, and propagate every non-zero exit; why: a failed lookup read as "absent" made tooling take the destructive branch.
17. Do not pass large values through environment variables or command lines to subprocesses; why: argument and environment limits fail only on big inputs, long after the tests pass.

## Landing pages, store listings and copy

18. When a user-visible feature changes, update every listing and every locale in the same PR; why: one locale or one store updated alone was raised again in later rounds.
19. Measure every locale's store text against its character limit, counted in characters; why: a translated description ran past the store's limit because only the source text was measured, and a byte count rejects accented text that is within it.
20. Make copy claim only what the app does, and update the privacy policy when a new host or data flow appears; why: marketing claims and privacy wording were checked against the code by the reviewer.

## Comments, KDoc and PR text

21. Re-read every comment, KDoc and docstring next to code you changed; why: comments describing the previous behaviour were flagged as contradictions.
22. Make the PR title and body describe the diff as it is now, not as first planned; why: PR text naming files or behaviour the diff no longer has failed the description check.

## Migrations

23. Take the next free migration number on the base branch's tip, not on your fork point, and update any ledger doc that records the numbers; why: two branches taking the same number, and a ledger that disagreed with the files, came back each round until renumbered.
24. For timestamp-named migrations, make the new one sort after the newest on the base; why: an out-of-order timestamp is applied in the wrong order or skipped.

## PR template and linked issues

25. Fill every section of the PR template; why: an empty or missing section failed the description pre-merge check, sometimes as a round's only finding.
26. Use `Closes #N` only when the PR delivers all of issue N, and `Refs #N` for part of it; why: a PR claiming to close an issue it only started failed the linked-issues check.
27. Keep the PR to one area and a handful of non-doc files where possible; why: PRs over about eight files took more than twice the rounds of smaller ones.
