# Glossary: merge queue

Terms the queue, its runbook and its agent runs use. Each name means the same thing in
[RUNBOOK.md](RUNBOOK.md), [SKILL.md](SKILL.md) and the commit history.

**Window**
The time one CodeRabbit review takes to come round: about an hour on the free plan. The queue spends
at most one review per window, so a PR's review is requested only when its window is due.

**Step**
One item of a queue's ordered list: a PR to merge (`N`), a stacked PR to retarget (`base:N`), or a PR to
close as superseded (`close:N:M`). A queue runs its steps in order and stops at the first one that fails.

**Stop**
A queue ending on a step that needs a person or an agent. It is announced as `STOP <pr>: <reason>` and
recorded with the steps left. A Stop is not a failure of the queue; it is the queue handing over.

**Event**
What starts an agent run: a Stop, a finished queue (`done`), a queue that vanished without recording an
exit (`died`), or a person's answer (`answer`). One Event is one Run.

**Run**
One headless agent session on one Event. It reads the state, acts, writes its report and restarts the
queue or blocks, then exits. A Run holds no context between Events; the state on disk is the only memory.

**Strike**
An earlier Stop on the same PR. The first Stop has no strikes; the Run that handles it chooses the cheap
model. A PR that keeps stopping accumulates strikes, and the strong model takes over from the second.

**Profile**
The settings for one repository's queue on one machine: its base branch, merge flags, bot policy, build commands
and files to copy into a worktree. One file per repo, kept outside the skill. Distinct from the committed Policy.

**Policy**
The committed, per-repository file `.merge-queue/config.yml`. It holds the required checks, the preflight
checks, the round cap, the bot policy, the login allow-list and the protected paths. It travels with the
repository, so every machine and every person applies the same rules. Distinct from the machine-local Profile.
Schema: [policy.example.yml](policy.example.yml); read with `bin/mqpolicy`.

**Preflight**
A deterministic gate that runs before any review is requested. A PR that fails Preflight is not sent to
CodeRabbit. `bin/preflight PR`; `nextpr.sh` runs it when `MQ_PREFLIGHT=1`.

**Blocked**
A state in which no run will act until a person answers: the Run wrote a question into the state, the
queue stays stopped, and the person is notified. `mq answer` ends it.

**Stack**
PRs where one's base is another's head branch. A stack merges in order, and each PR is retargeted onto the
base branch once the PR under it has merged.

**Round**
One CodeRabbit review that left at least one inline finding. `extras/rounds.sh` counts them. A review can be
COMMENTED while the decision stays CHANGES_REQUESTED, so the rounds count, not the review state, decides the cap.

**Round cap**
`MAX_ROUNDS` (default 10). Rounds 1 to 9 fix every valid finding. From round 10 on, only Major or Critical findings
are fixed, and the rest become issues. See RUNBOOK.md, "Round cap".

**Extra check**
A check the queue waits for although no ruleset requires it, listed per repo in `extras/checks.sh`. A missing one is
pending, and a failed one stops the queue.
