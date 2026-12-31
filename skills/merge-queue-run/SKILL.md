---
name: merge-queue-run
description: Run a CodeRabbit-paced merge queue, one PR per review window. Start, add to, stop, check, requeue or resume a queue; run the supervisor that owns it; choose its steps and windows; restart it after a fix. Use when the user says "queue these PRs", "run the merge queue", "merge the rest", or a queue reported STOP, DONE or DIED.
---

# merge-queue-run

Start, watch and restart the queue. The queue is scripts; you only start it, read its verdict, and restart it. The
long rules are in [RUNBOOK.md](../coderabbit-merge-queue/RUNBOOK.md); this file says what to run.

Set `MQ_HOME` to the `coderabbit-merge-queue` directory (see its router SKILL.md). Every command below is `"$MQ_HOME/bin/mq" …`.

## Before you start

1. A profile for the repo, in `~/.config/mq/profiles/<name>.env` (copy `profiles/example.env` from `MQ_HOME`). Its
   `REPO`, `BASE_BRANCH` and `REPO_DIR` must be right; `BASE_BRANCH` is `develop` under git flow.
2. Draft every queued PR that is not up next: `gh pr ready N --undo`. A ready PR spends a review on any push.
   Check with `gh pr list --json number,isDraft` afterwards.
3. Order the steps: dependencies first (stacked or conflicting PRs after what they build on), then the cheapest to review.
   Steps are `N` (a PR), `base:N` (retarget a stacked PR; a no-op if GitHub already did it) and `close:N:M` (close N as superseded by M).
4. Stacks whose base was squash-merged need a rebuild, not a retarget (RUNBOOK "Before a restart").

## Start, add, check

```bash
"$MQ_HOME/bin/mq" start myrepo 620 624 base:648 593    # run_in_background: true (its exit is the notification)
"$MQ_HOME/bin/mq" add myrepo 640                        # stops the queue and restarts it with the pending steps + these
"$MQ_HOME/bin/mq" status myrepo                         # verdict (RUNNING, DONE, STOPPED, DIED) and the end of state.md
"$MQ_HOME/bin/mq" answer myrepo "option a"              # answer a BLOCKED question; relaunches a run
```

- `mq start` refuses while the queue runs; use `mq add`. A queue that is only sleeping loses nothing when restarted.
- `mq start` freezes a copy of the skill under `~/.cache/merge-queue-run/`, so editing the originals while a queue runs is safe. Do not run a queue from `/tmp` or a scratchpad: temp cleaners delete files nothing has opened for a few days.
- Check `mq status` on every wake-up before reading anything else.
- `AUTO_REFILL=1` with no steps starts from every open PR (`extras/listprs.py`) and asks again when the list runs out.
- Run the queue by hand, without the notify-and-agent layer, with `QUEUE_TRACKED=1 BASE_BRANCH=develop "$RUN/extras/fullqueue.sh" 123 124 base:125` from a frozen copy (`mkdir "$RUN" && cp -R "$MQ_HOME"/. "$RUN"/`). The tracked start is required: an untracked start ends the queue silently.

## The supervisor (no agent between Stops)

```bash
"$MQ_HOME/bin/mq" supervisor myrepo 620 624 593         # run_in_background: true; one per profile
MQ_PROFILE=myrepo "$MQ_HOME/bin/mq" hold 624            # keep a PR out of the window; unhold lets it back
MQ_PROFILE=myrepo "$MQ_HOME/bin/mq" requeue 624         # waits (in the background) for green, then the head of the order
MQ_PROFILE=myrepo "$MQ_HOME/bin/mq" resume 624          # after the ruling is written in notes/624.md
MQ_PROFILE=myrepo "$MQ_HOME/bin/mq" stop-all            # the kill switch; --clear turns it off
```

- Each tick the supervisor reads the review slot, merges what is approved and green, skip-aheads the window to the
  next PR, runs Advice and Fix runs, and runs the pre-review lane. The full tick is in the supervisor's header
  (`bin/mqsupervisor`) and RUNBOOK "Supervisor".
- **Windows.** One review request per repository per `WINDOW` (default 3600 s) plus `MARGIN`. CodeRabbit's limit
  is per developer and per repository: two profiles on one repository share one stamp.
- **Skip-ahead.** A PR whose Fix run pushed and whose checks are green goes first; otherwise the first queued PR
  that is not held, blocked, in the inbox, fixing, laning, waiting on advice, or stacked on an open PR, and that passes Preflight.
- **Explicit review.** After `explicit_review_after` (5) reviewed pushes, or when reviews are paused, the window's
  request is one explicit full-review comment. The supervisor never approves.
- **Inbox.** A PR that needs a person pauses alone; the window goes on. Answer in `notes/N.md`, then `mq resume N`.

## When a stop arrives

A `STOP N: <reason>` line means the queue stopped on N. Find the reason's row in RUNBOOK's STOP table and follow it;
the fix itself is [merge-queue-fix](../merge-queue-fix/SKILL.md). Then restart from N with `mq add` (or `mq start`
with the `left:` steps). Do not restart a queue for a PR you did not fix.

- `done` (`Merge queue: all done`): run the bot sweep once (`mq bots`, [merge-queue-bots](../merge-queue-bots/SKILL.md)), then suggest the open drafts in merge order in `state.md`. Do not start the queue for them.
- `died`: find the last `merged`, `retargeted` or `closed` line in `queue.log`; if the next step is clear, restart from it after checking with `gh pr view` that it is not merged. Otherwise BLOCKED.

## Restart checklist

- Every queued PR that is not next is a draft; PRs opened while the queue runs go up as drafts and get marked ready on their turn.
- A stacked PR whose base merged: retarget (`gh pr edit M --base $BASE_BRANCH`) after checking `baseRefName`; GitHub often retargets it a few seconds after the merge.
- A PR that must not ship yet (a migration a merge would deploy) is held out of the list, not queued.
- A PR merged, or closed, leaves the restart list. `mq requeue` and the order drop them automatically; a hand-written `mq start` list does not.
- Extra checks (a job no ruleset requires, which the queue waits for too) are listed per repository in `extras/checks.sh`; `EXTRA_CHECKS` overrides them.

## Known gaps

- `gh pr update-branch` runs with its output discarded, so a branch that conflicts with its base shows up only as `merge refused`, after the review was spent. Check `mergeable` again before requesting the review.
- A dated backlog or changelog section that several PRs append to conflicts on every merge: resolve as the union of both sides under one heading.
- The Claude adapter has been exercised only against the fake `claude` in the tests, not yet against a real queue.
