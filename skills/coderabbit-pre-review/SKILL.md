---
name: coderabbit-pre-review
description: Catch, before a reviewer does, the findings that keep sending PRs back for another round — git path handling in shell, unpaginated API reads, swallowed read failures, locale key drift, store listings out of step, migration numbers that collide, test names a compiler refuses, docs and PR text that no longer match the code. A deterministic script over the branch's diff, plus a checklist for the judgement calls. Use before opening a PR or marking it ready, in every Fix run before the push, and as part of the merge queue's Preflight.
license: Apache-2.0
---

# coderabbit-pre-review

Every review round costs a review window (about an hour on CodeRabbit's free plan). Most rounds after the
first are not new problems: they are the same few kinds of finding, raised one at a time. This skill finds those
kinds before the review is asked for. Two layers:

1. **`bin/prereview`**: deterministic checks over `git diff BASE...HEAD`. Same input, same answer. Only lines the
   diff adds are judged, so an old line in a touched file never fails.
2. **[checklist.md](checklist.md)**: the questions a script cannot answer (is this sentence still true? would this
   test fail without the fix?). An agent works through it on its own diff.

## When to use

- Before opening a PR, or before un-drafting one.
- In every Fix run, after the fix and before the push: a fix that introduces a new finding spends the next round.
- In the merge queue's Preflight: `coderabbit-merge-queue/bin/preflight` runs `prereview` on the PR's diff and
  turns each `FAIL` into a Preflight FAIL, so the PR is not sent to review.

## Running it

```bash
P=<this skill's directory>
"$P/bin/prereview" origin/main             # BASE; HEAD defaults to HEAD
"$P/bin/prereview" --checks shell-tooling,test-names origin/develop
"$P/bin/prereview" --body pr-body.md origin/main HEAD   # the PR body, for pr-text-drift
```

Output, one line per finding: `FAIL path:line check: message`, `WARN path:line check: message`, and
`PASS -:0 check: ok` for a check with nothing to say. Exit 1 when any line is FAIL. `HEAD` need not be checked
out: the checks read git objects, so preflight can run them on a fetched PR head without touching the working
tree. A line that is deliberately an exception carries `prereview: ok` and a reason next to it.

## Checks

| Name | Fails on | Needs config |
|---|---|---|
| `shell-tooling` | in a changed shell file (`.sh`, `.bash`, or a sh/bash shebang): `git diff/ls-files/status/show … --name-only` without `-z`; a `gh api` list endpoint read without `--paginate`; a read (`$(…)`, `cat`, `gh`, `git`…) ending in `\|\| true` / `\|\| echo ""` | no |
| `key-parity` | a changed locale file whose siblings lack or add keys: `res/values*/strings.xml`; `<lang>.ts`, `.js` or `.json` under `i18n/`, `locales/`, `lang/` or `translations/`; extra groups in `preflight.key_parity` | no |
| `store-parity` | one file of a `preflight.parity_groups` group changed without the rest; a file over the group's `max_chars` (characters, not bytes) | yes |
| `migration-ledger` | a new numbered migration in `preflight.migrations[].dir` whose number the base branch's **tip** already has, or that is not the next free number (`sequential`) or does not sort after the newest (`increasing`) | yes |
| `test-names` | a backticked test name in `preflight.test_names.paths` (default `*/commonTest/*`) with a character from `illegal` (default `,.;:/\<>[]`; a comma is the one seen to break a native build, the rest are a guess) | no |
| `docs-drift` | WARN only: a doc line (`preflight.docs`, default `docs/*.md`, `README.md`) naming in backticks an identifier the diff removed from the code and that no longer occurs outside the docs | no |
| `pr-text-drift` | WARN only: the PR body or a commit message names a file the diff does not touch | no |

A custom check is an entry with `cmd` (see the Policy below): it runs with the changed files matching `paths` as
`"$@"`, from the checkout's top, and fails on a non-zero exit. It runs only when the commit under review is the
checkout's `HEAD`.

## Configuration

The checks come from the repository's Policy, `.merge-queue/config.yml`, key `preflight` (schema and comments in
[`../coderabbit-merge-queue/policy.example.yml`](../coderabbit-merge-queue/policy.example.yml)). `prereview` reads
it from `$MQ_POLICY` when set (preflight sets it to the base branch's copy), else from HEAD's tree, and parses it
with `coderabbit-merge-queue/bin/mqpolicy` (`$MQPOLICY` overrides the path). With no Policy, or no
`preflight.checks`, it runs the checks that need no configuration.

## Tests

```bash
"$P/test/prereview-test.sh"   # needs git, python3, jq; one temp repo per case
```

Each check has a case it must flag and one it must pass. `coderabbit-merge-queue/extras/test/queue-test.sh` runs
this suite too.

## Limits

- `key-parity` reads TS/JS dictionaries by brace depth, not with a parser: one `key: value` per line works, keys
  built at run time do not.
- `shell-tooling` is a line scan. A command split over continuation lines is judged line by line.
- `docs-drift` and `pr-text-drift` only warn. They point at lines to re-read; they cannot tell a stale claim from
  a historical one.
