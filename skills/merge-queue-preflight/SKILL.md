---
name: merge-queue-preflight
description: The deterministic gate a PR passes before its CodeRabbit review is requested, the repository's Policy that sets it, the pre-review checks behind it, and the pre-review lane that runs the gate on queued drafts. Use when a queue stopped with "preflight failed", when writing or reading the Policy (.merge-queue/config.yml), or when setting up the lane.
---

# merge-queue-preflight

Preflight refuses a PR before a review is spent on it. The lane runs the same gate on the next queued drafts so the
findings are fixed while the PR still waits. Set `MQ_HOME` to the `coderabbit-merge-queue` directory.

## The gate

```bash
PREFLIGHT_GIT_DIR=$WORKTREE "$MQ_HOME/bin/preflight" N     # prints PASS|WARN|FAIL <check>: <text>; exit 1 on any FAIL
"$MQ_HOME/bin/preflight" --draft-on-fail N                  # also drafts a ready PR that fails
```

| Check | FAILs when |
|---|---|
| `github` | a read from GitHub did not answer (a dropped network; nothing was spent) |
| `mergeable` | the PR conflicts with its base |
| `required-checks` | a required check is red before any review was asked |
| `policy-checks` | a Policy `required_checks` entry is red |
| `threads` | a root review comment has no reply (the review Fix run's job) |
| `author` | the author is not in the Policy's `allow_logins` (or the owner) |
| `template` / `links` | the PR body lacks a template heading, or `Closes`/`Refs` is wrong (edit the body; no push) |
| `size`, `protected`, `prereview` | warnings or FAILs on size, protected paths, or the pre-review checks |

`prereview` runs the [coderabbit-pre-review](../coderabbit-pre-review/SKILL.md) skill over `git diff BASE...HEAD` in
`PREFLIGHT_GIT_DIR`. Its FAIL lines name `path:line`; fix those, not the message. The queue's `nextpr.sh` runs the
gate after the round-cap check when `MQ_PREFLIGHT=1`; a FAIL stops with `STOP N: preflight failed: <first FAIL> (no review spent)`.
Work through [its checklist](../coderabbit-pre-review/checklist.md) for the judgement calls a script cannot make.

Preflight reads the Policy from the PR's **base** branch, so a PR cannot loosen its own gate.

## The Policy

The repository's rules, committed as `.merge-queue/config.yml` and the same for everyone. The schema, with a comment
per key saying what reads it, is [policy.example.yml](../coderabbit-merge-queue/policy.example.yml).

```bash
"$MQ_HOME/bin/mqpolicy" get round_cap --default 10
"$MQ_HOME/bin/mqpolicy" list required_checks
"$MQ_HOME/bin/mqpolicy" --file path/to/config.yml json
```

It reads a documented YAML subset (nested maps, block or flow lists of scalars or maps, quoted scalars, true/false,
integers, `#` comments). Anything outside it is refused with exit 2, never guessed at. Keys you add must be in that subset.

The Profile is one machine's settings (`~/.config/mq/profiles/`); the Policy is the repository's. Do not put one in the other.

## The pre-review lane

While one PR holds the CodeRabbit slot, the next `lane.k` (default 3) queued drafts wait. The lane runs the gate on them,
once per head SHA, at most `lane.max_runs` (2) times per PR. A FAIL it can act on (mergeable, required checks, Policy
checks, prereview) starts a lane Fix run on the cheap model, which pushes to the draft (no review is spent). The lane
never marks a PR ready, never requests a review and never posts on GitHub. A lane run that fails leaves the PR queued.

- Off: `lane.k: 0` in the Policy. Manual pass: `"$MQ_HOME/bin/mq" lane myrepo`.
- Optional second reviewer on lane PRs: `reviewers.sourcery: true` with a `reviewers.sourcery_request_cmd`. Off by
  default because it runs a command the repository names, on the supervisor's machine with its credentials; see
  [ADR 0003](../../docs/adr/0003-lane-and-advice-runs.md).

Details and the lane brief: RUNBOOK.md "Lane".
