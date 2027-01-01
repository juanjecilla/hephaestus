# 0001. Merge-queue agents run per event, not as one long session

## Context

The merge queue runs one PR at a time behind CodeRabbit's review gate. When a PR stops the queue, an
agent fixes it, and the queue carries on. For a while that agent was one long session that also held
the queue: it slept through review windows, handled every stop, and kept its context between them.

Over a backlog that ran for days, most of the cost was cache rewrites, not thinking. The session sat
idle past the prompt cache's time-to-live many times over, and each wake rewrote most of a large
context, even right after a compaction. Compacting earlier made each rewrite smaller but made them more
frequent. A keep-alive that touched the session about every fifty minutes roughly halved the cost, but
it was a workaround for idle time, not a fix for it.

The queue scripts already keep the clock: a window is a sleep, and a stop is an exit with a record.
The agent does not need to be alive between those points.

## Decision

Each Stop or finished queue starts a fresh, headless agent Run. The Run reads the state from disk
(state.md, the queue's exit record, the queue log), acts, appends a report, proposes a restart (the steps,
in `restart.steps`) or writes a BLOCKED question, and exits. The adapter starts the proposed restart
through `mq start` only after the Run exited successfully (ADR 0002), so a Run that times out or
fails never leaves a queue merging behind it. There is no session between Events, so there is no
idle context to keep warm and nothing for autocompact to tune.

The runbook is portable markdown. A thin adapter per harness starts the run. The Claude Code adapter
is the first; it runs `claude -p` with an explicit allowlist and no bypass of permissions. The model
is chosen from strikes on the PR: a cheap model first, a strong one after repeated stops or a
`needs-advice`, and a block for a person after that.

A profile lock serialises runs for one repo, so two events cannot act at once, and a run that hits a
question stops the queue rather than guessing.

## Consequences

- Cost tracks the number of Stops, not the length of the backlog. Idle time costs nothing.
- Each Run starts cold and re-reads the state, so the state must hold everything a run needs. The
  report and `state.md` are part of the contract, not a log.
- A run that dies or times out leaves the queue stopped and asks for a person. It does not retry
  silently, so a stuck run is visible at once.
- Every harness needs its own adapter. The contract for one is in
  `skills/coderabbit-merge-queue/adapters/README.md`; a second harness is a follow-up issue.
- The queue scripts must notify on every exit, including death, because the agent no longer waits
  in the session. `status.sh` and the watchdog in `mq` cover the death case.
