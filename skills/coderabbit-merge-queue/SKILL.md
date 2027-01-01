---
name: coderabbit-merge-queue
description: Merge a backlog of PRs one at a time behind CodeRabbit's rate-limited review gate — a background queue that updates, requests review, waits, and merges only on a clean approval with green CI, stopping on anything else for you to fix and restart. Use when several PRs are waiting on CodeRabbit approval, the user says "queue these PRs", "merge the rest", "run the merge queue", or reviews are rate limited.
---

# CodeRabbit merge queue

CodeRabbit's free OSS plan gives **about one review per hour** (its incremental
review), and every push to an open non-draft PR spends one. Firing review
requests at every open PR gets them all rate-limited for an hour or more. This
skill runs PRs **in series**, one per review window, in the background, and
hands control back the moment anything needs judgement.

## What is where

- [RUNBOOK.md](RUNBOOK.md): what to do when the queue stops, finishes or dies.
  It is portable markdown: any agent that can run shell commands can follow it
  headless. The STOP table, the round cap, extra checks, fixer rules, bot-PR
  handling and the report shape live there.
- [queue.sh](queue.sh) and [extras/](extras/): the scripts. `fullqueue.sh` runs
  one ordered step list (`N`, `base:N`, `close:N:M`); `status.sh` reads its
  exit record (`RUNNING`, `DONE`, `STOPPED`, `DIED`); `unanswered.sh` counts
  CodeRabbit's unanswered root comments before any resolve, and fails rather
  than print `0` when it cannot read them. `nextpr.sh`, `fullreview.sh` and
  `chain.sh` do one PR; `checks.sh` is the CI wait (required checks plus the
  extra checks); `rounds.sh` counts CodeRabbit's rounds (and, like
  `unanswered.sh`, prints nothing rather than a guess); `stacks.sh` finds
  stacked PRs; `listprs.py` lists the open PRs in merge order.
- [agents/](agents/): two fixer agents (`merge-queue-fixer`, and the `-opus`
  upgrade) for a session that orchestrates the queue itself; see **Fixers**.
- [GLOSSARY.md](GLOSSARY.md): the terms (Window, Step, Stop, Run, Strike,
  Profile, Blocked, Stack, Round, Extra check).
- [bin/mq](bin/mq): the CLI that starts a queue, adds to it, shows its status
  and answers a BLOCKED question. It runs a queue from a frozen copy of this
  skill and launches an agent run (see [adapters/](adapters/)) on every stop.
- [references/lessons.md](references/lessons.md): the incident behind each rule.
  Read it before changing a script. [references/ci-token-patterns.md](references/ci-token-patterns.md)
  covers a PR that adds a bot which pushes from CI.

## Running it by hand

Draft every queued PR that is not up next (`gh pr ready N --undo`): a ready PR
spends a review on any push to it. Then start the queue as a tracked background
command, so its exit is seen:

```bash
Q=<this skill's directory>
QUEUE_TRACKED=1 BASE_BRANCH=develop "$Q/extras/fullqueue.sh" 123 124 base:125 126   # run_in_background: true
```

A queue started this way writes its exit record to `last-exit` beside `fullqueue.sh` (or to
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

Run the scripts from this skill directory, or from a copy under `~/.cache`,
never from `/tmp` or a session scratchpad: temp-directory cleaners delete files
nothing has opened for a few days, and a queue sleeping through review windows
for days lost `nextpr.sh` that way. Do not edit a script while a queue runs
it. Run each queue from its own frozen copy, and edit the originals here:

```bash
RUN=~/.cache/merge-queue-run/$(basename "$PWD")-$(date +%Y%m%d-%H%M%S)
mkdir -p "$RUN" && cp queue.sh extras/*.sh extras/*.py "$RUN"/ && cd "$RUN"
```

Steps are `N` (a PR), `base:N` (retarget a stacked PR; a no-op if GitHub already
did it) and `close:N:M` (close N as superseded by M). `BASE_BRANCH` defaults to
the repo's default branch; set it under git flow, where PRs target `develop` but
`main` is the default. Add PRs by stopping the queue and restarting it with the
longer list: a queue that is only sleeping loses nothing. `AUTO_REFILL=1` with no
steps starts from every open PR (`extras/listprs.py`), and asks again when the
list runs out.

`extras/status.sh` says what a queue is doing (RUNNING, DONE, STOPPED, DIED);
check it on every wake-up before reading anything else.

## Extra checks

Some repos want the queue to wait for a check that no ruleset requires (a job
that runs only on ready PRs, for example). The list is per repo, in
`default_extra_checks` in `extras/checks.sh`; `EXTRA_CHECKS="a|b"` overrides it,
and empty switches it off. Only a pass is green. A name counts only when a
workflow on the PR's base branch defines a job that reports under exactly that
name, so other repos and older bases do not stall.

## Fixers

A STOP is fixed by a **fresh** fixer, never a resumed one: a resumed fixer
re-reads its whole history on every turn. The fixer owns one PR's fix and
returns a fixed report (`pr`, `pushed`, `replies`, `issues`, `ready-to-restart`,
`needs-advice`, `needs-user`); the orchestrator alone starts and stops queue
processes. Fixers never wait for CI or a review. `merge-queue-fixer` runs on a
cheap model, and `merge-queue-fixer-opus` is the upgrade for a hard finding or
after two strikes. Install them once with
`cp "$Q"/agents/*.md ~/.claude/agents/`. The event-driven runs in
[RUNBOOK.md](RUNBOOK.md) are fresh by construction, since each one starts from
the state on disk.

## Tests

```bash
Q=<this skill's directory>
"$Q/extras/test/queue-test.sh"   # needs jq; runs every script against a fake gh and fake claude
```

`extras/test/queue-test.sh` runs every script with every pause set to zero. The
fake `gh` (`extras/test/fake-gh`) answers `--json … -q FILTER` by running FILTER
over a JSON fixture, and returns the k-th fixture on the k-th call, for checks
that change while the queue waits. A `--watch` over a pending check is recorded
as a stall, since the real one would block. Each stop reason has a case, and so
does each incident a script was changed for.

## Known gaps

- `gh pr update-branch` runs with its output discarded, so a branch that
  conflicts with the base only shows up as `merge refused` *after* CodeRabbit
  has spent a review on it. Check `mergeable` again before requesting the
  review. For now, treat `merge refused` on an APPROVED PR as a conflict
  first: merge the base in; when the conflict is docs-only, the approval stands.
- A dated backlog or changelog section that several PRs append to conflicts on
  every merge. Resolve as the union of both sides under one heading.
- The Claude adapter has been exercised only against the fake `claude` in the
  tests, not yet against a real queue. It needs Claude Code 2.1.314 or later.
