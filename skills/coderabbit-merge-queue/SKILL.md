---
name: coderabbit-merge-queue
description: Merge a backlog of PRs one at a time behind CodeRabbit's rate-limited review gate — a background queue that updates, requests review, waits, and merges only on a clean approval with green CI, stopping on anything else for you to fix and restart. Use when several PRs are waiting on CodeRabbit approval, the user says "queue these PRs", "merge the rest", "run the merge queue", or reviews are rate limited.
---

# CodeRabbit merge queue

CodeRabbit's free OSS plan gives **about one review per hour**, and every push
to an open non-draft PR spends one. Firing review requests at every open PR
gets them all rate-limited. This skill runs PRs **in series**, one per review
window, in the background, and hands control back the moment anything needs
judgement.

## What is where

- [RUNBOOK.md](RUNBOOK.md): what to do when the queue stops, finishes or dies.
  It is portable markdown: any agent that can run shell commands can follow it
  headless. The STOP table, fixer rules, bot-PR handling and the report shape
  live there.
- [queue.sh](queue.sh) and [extras/](extras/): the scripts. `fullqueue.sh` runs
  one ordered step list (`N`, `base:N`, `close:N:M`); `status.sh` reads its
  exit record (`RUNNING`, `DONE`, `STOPPED`, `DIED`); `unanswered.sh` counts
  CodeRabbit's unanswered root comments before any resolve, and fails rather
  than print `0` when it cannot read them.
- [GLOSSARY.md](GLOSSARY.md): the terms (Window, Step, Stop, Run, Strike,
  Profile, Blocked, Stack).
- [bin/mq](bin/mq): the CLI that starts a queue, adds to it, shows its status
  and answers a BLOCKED question. It runs a queue from a frozen copy of this
  skill and launches an agent run (see [adapters/](adapters/)) on every stop.
- [references/lessons.md](references/lessons.md): the incident behind each rule.
  Read it before changing a script.

## Running it by hand

Draft every queued PR that is not up next (`gh pr ready N --undo`): a ready PR
spends a review on any push to it. Then start the queue as a tracked background
command, so its exit is seen:

```bash
Q=<this skill's directory>
QUEUE_TRACKED=1 BASE_BRANCH=develop "$Q/extras/fullqueue.sh" 620 624 base:648 593   # run_in_background: true
```

A queue started this way writes its exit record to `extras/last-exit` (or to
`QUEUE_EXIT_FILE` if you set it), not to a profile's state, so `mq status` does
not see it and no agent run starts on its stop. When it prints a `STOP` line,
recover from that line yourself:

1. `"$Q/extras/status.sh"` confirms the queue is `STOPPED` and prints the stop
   line and the steps left.
2. Find the line's reason in RUNBOOK.md's **STOP table** and follow the row and
   its fixer rules. Ignore the runbook's `mq` and `$STATE` steps; the stop line,
   `status.sh` and the queue's own output are what you have.
3. Restart with the same command and the steps the row names, out of
   `status.sh`'s `left:` list: usually from the PR you fixed, but without a PR
   the row says to leave out (`closed without merging`) or one that turned out
   done. If no step is left, the queue's work is finished; do not restart.

To run it with notifications and an agent on every stop, use `mq start <profile>
<steps>` instead (see "Merge queue: usage" in the repo README). The adapter then
gives each run the profile, the state directory and `mq` on its `PATH` (`mq status`
only: a run proposes a restart in `restart.steps`, and the adapter starts it once
the run has succeeded), and the run follows [RUNBOOK.md](RUNBOOK.md) from the top.

## Tests

```bash
Q=<this skill's directory>
"$Q/extras/test/queue-test.sh"   # needs jq; runs every script against a fake gh and fake claude
```

## Known gaps

- `gh pr update-branch` runs with its output discarded, so a branch that
  conflicts with the base shows up only as `merge refused` after CodeRabbit
  has spent a review on it.
- A dated backlog or changelog section that several PRs append to conflicts on
  every merge. Resolve as the union of both sides under one heading.
- The Claude adapter has been exercised only against the fake `claude` in the
  tests, not yet against a real queue. It needs Claude Code 2.1.314 or later.
