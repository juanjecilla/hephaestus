# 0003. A pre-review lane on the next drafts, a read-only Advice run, and an optional second reviewer

## Context

ADR 0002 gave the queue a deterministic supervisor and guarded headless Fix runs. Two kinds of waiting were
left.

**The other PRs wait for the slot.** One PR holds the CodeRabbit slot for at least a window, about an hour.
The PRs behind it sit untouched until their turn. Then their first round often raises findings a script or a
checklist would have caught. In one month of one backlog, about half the rounds were Minor-only. The
pre-review clusters (doc claims, stale state, weak tests, shell-tooling slips, locale and store parity,
migration numbering) come up again and again. Drafts draw no CodeRabbit review, so work on a draft costs no
review.

**A question stops the PR until a person reads it.** The cheap Fix run returns `needs-advice` whenever it would
dispute a finding or touch design. Under ADR 0002 that went straight to the person's inbox. Many of those
questions are engineering calls inside the PR that a strong model can answer by reading the code. Others
(product behaviour, user data, sync, migrations, security, another PR) must stay with the person.

**A second reviewer was tried.** Sourcery ran beside CodeRabbit on the same backlog: 170 findings, of which
about 4% were raised again later by CodeRabbit, and no measurable drop in rounds per PR. Some repositories may
still want it.

## Decision

**A lane.** Each supervisor tick, after the window, the lane (`bin/mqlane`) takes the next `lane.k` (3) PRs of
the order that are queued drafts. It never takes the PR in the CodeRabbit slot, or a held, Blocked, fixing,
fixed, resolving or merging PR, or one with an inbox entry. For each, at most once per head SHA, it runs
Preflight, which runs `prereview`. A FAIL a lane run can act on (not unanswered review threads, which belong
to the review Fix run) starts a **lane Fix run** (`fix.sh --lane`):
the same guards as a review Fix run, on the cheap model, from a lane brief that fences the gate output as
data and points at the pre-review checklist. The run pushes to the draft. A PR gets at most `lane.max_runs`
(2) lane runs. The lane never marks a PR ready, never requests a review and never comments. A lane push may
touch no protected path, because no finding named one. A lane run claims no Family paths and adds no strike,
because no review was spent. The PR is `queued` again afterwards. A lane run that fails while the branch did not
move leaves the PR `queued`: the lane is optional, so its failure does not take a reviewable PR out of the
queue. A PR a lane run is working on is `laning`,
and the window skips it.

**Sourcery as a Policy switch, off by default.** `reviewers.sourcery: true` with a
`reviewers.sourcery_request_cmd` makes the lane request a review once per head
(`bash -c "$cmd" _ <owner/repo> <pr>`). Over later ticks it waits up to `reviewers.sourcery_wait` for a
comment by `reviewers.sourcery_login`, and never sleeps inside the tick. Only that exact login's comments
reach the lane brief, fenced like CodeRabbit's. A look-alike login is dropped. No tool is hard-coded: the
repository names the command.

**An Advice run before the person.** A Fix run that reports `needs-advice` records the question and moves the
PR to `advice-queued`, while the PR has Advice runs left (`advice.max`, 2). The supervisor then starts one
read-only Advice run (`advice.sh`) on the strong model:

- It has Read, Grep and Glob, and no shell, no file writes, no network tools, no MCP servers and no token.
- It receives the question (fenced, since an agent that read reviewer text wrote it), the brief and the notes.
- It must answer `{"scope": "in"|"out", "area": <one of a closed list>, "ruling": <text>}`. The answer is
  validated (`bin/mqadvice`), and anything else is rejected.

`scope: in` in an area outside `advice.block_areas` (default: product behaviour, data, sync, migrations,
security, another PR) appends the ruling to `notes/<pr>.md`, labelled as an agent's, and starts a fresh Fix run
of the same kind. Anything else Blocks the PR: an inbox entry with the question and the answer, and a
notification.

**Per-PR queues are never blocked.** Every pause added here pauses one PR: a lane run, a Sourcery wait, an
Advice run, a Blocked ruling. The window keeps going to the next PR that is ready.

## Consequences

- Drafts reach their first CodeRabbit round with the deterministic findings already fixed. The cost is cheap
  model runs that spend no review. They are bounded by `lane.k`, `lane.max_runs` and the Fix-run budget.
- Up to `lane.k` lane runs and the review Fix runs can run at once, each in its own worktree. Nothing yet caps
  the total number of concurrent runs across kinds (issue #18).
- The Advice run's area is the model's own label. The closed list and the block list keep a mislabel from
  becoming free-form, but a question about a blocked area labelled `code` would pass (issue #21). The fresh Fix run that
  follows still runs behind every guard, and its push is verified.
- An accepted ruling is text from a model that read untrusted input, and it reaches the next brief as a ruling.
  It is length-capped, cannot mention `@coderabbitai`, and is headed as an agent's ruling so a person reading the
  notes can tell it from their own. A person's ruling still wins: the prompt tells the Advice run that a
  contradiction is out of scope.
- The Sourcery request command comes from the committed Policy. It runs on the supervisor's machine, with the
  supervisor's credentials and no sandbox. The Policy is read from the base branch, so only a merged change can
  set it. It is still code execution configured by the repository, and the reason the switch is off by default
  (sandboxing it: issue #20).
- `mq resume` resets a PR's Advice-run count along with its strikes. A person's answer starts a fresh budget.
