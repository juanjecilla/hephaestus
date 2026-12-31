---
name: merge-queue-fix
description: Fix one PR that a merge queue stopped on, or run a guarded headless Fix run on it. Covers the brief, the seven-line report, the round rules (fix every valid finding through round 5, issues from round 6, Majors only at the cap), Family and strikes, the read-only Advice run, and the fixer agents. Use when a queue reports STOP with a review or CI reason, or a Fix run is needed for a PR.
---

# merge-queue-fix

A STOP is fixed by a **fresh** fixer, never a resumed one: a resumed fixer re-reads its whole history on every turn.
The fixer owns one PR's fix and returns a fixed report. The orchestrator alone starts and stops queue processes.
The rows of the STOP table, the guards and the inbox are in [RUNBOOK.md](../coderabbit-merge-queue/RUNBOOK.md); set
`MQ_HOME` to the `coderabbit-merge-queue` directory (see its router SKILL.md).

## Two ways to fix

- **In a session**: read the STOP row, then fix as the fixer agent `merge-queue-fixer` (cheap) or
  `merge-queue-fixer-opus` (after two strikes, or a hard finding). Hand the agent the STOP line, the row, the
  earlier rounds' SHAs and `notes/<pr>.md`. Install the agents with `bin/mq-install --apply` (they go to `~/.claude/agents`).
- **Under the supervisor**: `"$MQ_HOME/bin/mq" fix PR` runs a headless Fix run behind every guard. Build its brief
  first with `"$MQ_HOME/bin/mq" brief PR`, which prints the model it will use, or `BLOCKED` from the third strike.

## The fixer's protocol

1. Check the PR is a draft (`gh pr view N --json isDraft`); if not, `gh pr ready N --undo` **before** any push.
2. Check out the PR branch in the worktree. Verify each finding against the code: a finding can be wrong. Dispute one
   only with evidence, and reply with the reason.
3. Fix every valid finding in **one** push. Run the touched module's tests first (the Profile's `BUILD_CMD`).
4. Run the pre-review checks before the push: `prereview origin/$BASE_BRANCH` must print no FAIL, and work through
   `coderabbit-pre-review/checklist.md` for what the fix touched. See [merge-queue-preflight](../merge-queue-preflight/SKILL.md).
5. Reply to every root review comment **after** the push lands ("Valid, fixed in `<sha>`: …", or why not).
6. File an issue for anything valid but out of scope. Never use an issue to avoid a valid fix in rounds 1 to 5.
7. Do not wait for CI or a review after the push. Return the report; the queue's own check wait covers the run.
8. Return **needs-advice** without pushing when you would dispute a finding, the fix changes a design or public API,
   a CI failure is not understood after one read of its log, or the change touches security, migrations or user data.
   Return **needs-user** only for what no run can decide (a product choice, a credential, a decision to ship).

Never: merge, `--admin`, mark ready, request a review, touch a PR outside the event, or print a secret.

## The report

The final message is exactly seven lines; `bin/mq report-check FILE PR` validates it. A malformed report Blocks the PR.

```
pr: N
pushed: <sha|none>
replies: <count>
issues: <#N, #M|none>
ready-to-restart: yes|no
needs-advice: <question + minimal excerpt|none>
needs-user: <question|none>
```

## Round rules

The Policy's `fix_all_through_round` (default 5) and `round_cap` (default 10). A round is one CodeRabbit review with findings.

| Round | The round has a Major or Critical | No Major or Critical |
|---|---|---|
| 1 to 5 | fix every valid finding | fix every valid finding |
| 6 to 9 | fix every valid finding | **issues** only: no code change; one issue per finding, reply with its number |
| 10 (the cap) and on | Majors only: fix them (one push, tests first); one issue per Minor or nit | issues, as above |

Counting is lifetime: the supervisor counts reviews that carry a Run ID, so a restart cannot reset the count. Most
later rounds are COMMENTED while the decision stays CHANGES_REQUESTED, so the review state is no guide.

## Family and strikes

- A **strike** is a Fix run that ends `ready-to-restart: no`, or a new round that flags a **Family** path again
  after a Fix run claimed to fix it. A new round by itself is not a strike.
- A **Family** is a path flagged in two or more rounds. The brief tells the fixer to sweep the whole family, write
  an invariants table and add a table-driven test.
- The brief picks the model: the cheap one by default; the strong one from the first strike or when the newest round
  touches a Family; Blocked at the third strike.

## Advice run

A Fix run that asks a question does not go straight to a person. While the PR has Advice runs left (`advice.max`, 2),
`bin/mq advice PR` runs one **read-only** Advice run on the strong model: Read, Grep and Glob only, no shell, no
network, no MCP servers. It answers one JSON object, `{"scope": "in"|"out", "area": …, "ruling": …}`, which
`bin/mq advice-check` validates. `scope: in` in an area outside `advice.block_areas` writes the ruling to
`notes/<pr>.md`, labelled as an agent's, and the PR gets a fresh Fix run. Anything else goes to the inbox.

The prompt and the output contract: [adapters/claude/advice-prompt.md](../coderabbit-merge-queue/adapters/claude/advice-prompt.md).

## Guards

Every headless Fix run passes the five guards in RUNBOOK.md "Guards": the kill switch, the same repository and an
allowed author, an allow-listed brief (fenced as data), a narrow tool harness, and a checked result (`report-check`,
then `verify-push`). A violation is not reverted; the PR is Blocked and the person decides.

## Files

- [agents/merge-queue-fixer.md](agents/merge-queue-fixer.md) and [agents/merge-queue-fixer-opus.md](agents/merge-queue-fixer-opus.md): the two fixer agents. Edit them together.
- `bin/mq brief`, `bin/mq fix`, `bin/mq report-check`, `bin/mq verify-push`, `bin/mq advice`, `bin/mq advice-check`.
