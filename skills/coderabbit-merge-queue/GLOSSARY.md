# Glossary: merge queue

Terms the queue, its runbook and its agent runs use. Each name means the same thing in
[RUNBOOK.md](RUNBOOK.md), [SKILL.md](SKILL.md) and the commit history.

**Window**
The time one CodeRabbit review takes to come round: about an hour on the free plan. The queue spends
at most one review per window, so a PR's review is requested only when its window is due. The window is per
repository: every queue on one repository shares one stamp, and queues on different repositories run side by side.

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
For v1 event runs: an earlier Stop on the same PR. The first Stop has no strikes; the Run that handles it chooses the
cheap model, and the strong model takes over from the second. For the supervisor: a Fix run that ends
`ready-to-restart: no`, or a Round that flags a Family path again after a Fix run claimed to fix it (a new Round alone
is not one). The strong model takes over from the first; the third Blocks the PR.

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
One CodeRabbit review carrying a Run ID: one reviewed push. The supervisor counts a PR's rounds over its whole
lifetime, from GitHub, so a restart cannot reset them. v1's `extras/rounds.sh` counts the reviews that left an inline
finding instead. A review can be COMMENTED while the decision stays CHANGES_REQUESTED, so the rounds count, not the
review state, decides the rule.

**Round cap**
`round_cap` in the Policy (`MAX_ROUNDS` for v1, default 10), with `fix_all_through_round` (`FIX_ALL_THROUGH`, default
5). Rounds 1 to 5 fix every valid finding. From round 6, a round with no Major or Critical finding becomes one issue
per finding, and the PR is resolved and merged. From round 10, only Major or Critical findings are fixed, and the rest
become issues. See RUNBOOK.md, "Round cap".

**Reviewed push**
A push CodeRabbit reviewed (one Round). After five, its automatic reviews pause, so the supervisor asks with one
explicit `@coderabbitai full review` per window.

**Family**
A path CodeRabbit flagged in two or more Rounds. A Fix run on a Family sweeps the whole family: an invariants table
and a table-driven test, not only the lines named.

**Supervisor**
The deterministic process (`mq supervisor`) that owns every mechanical step of a queue: the order, the window, review
reading, merges and Fix runs. One per profile. See RUNBOOK.md, "Supervisor", and docs/adr/0002.

**Skip-ahead**
How the supervisor fills a window: the first PR that is ready now takes it. A Blocked, held, fixing or stacked PR
never holds the window for the others.

**Brief**
The file a Fix run works from, `$MQ_RUN/briefs/<pr>.md`, built by `mq brief` from allow-listed comments only, each
fenced as untrusted data.

**Fix run**
One guarded headless agent run on one PR (`mq fix`), started by the supervisor. It fixes, replies, pushes and reports;
it never merges, never readies a PR and never mentions `@coderabbitai`.

**Lane**
The pre-review checks the supervisor runs on the next `lane.k` (3) queued drafts while another PR holds the
CodeRabbit slot: Preflight with prereview, optionally a Sourcery review, and on findings a cheap lane Fix run that
pushes to the draft. Drafts draw no review, so the lane spends none. A Lane never runs on the PR in the slot, never
marks a PR ready, looks at each head SHA once, and gives a PR at most `lane.max_runs` (2) runs. See RUNBOOK.md, "Lane".

**Advice run**
A read-only run (Read, Grep and Glob only, the strong model) that answers the question a Fix run asked with
`needs-advice`, as `{scope, area, ruling}`. It changes nothing itself. An in-scope ruling outside the Policy's
`advice.block_areas` goes into `notes/<pr>.md` and a fresh Fix run starts; anything else goes to the person.
At most `advice.max` (2) per PR. See RUNBOOK.md, "Advice run".

**Inbox**
`$MQ_RUN/inbox/<pr>.md`: a question for the person about one PR (needs-user, Blocked, or a needs-advice the
Advice run could not settle). Only that PR
waits. `mq resume` clears it once the ruling is in `notes/<pr>.md`.

**Kill switch**
`$MQ_RUN/STOP_ALL` (`mq stop-all`) or `MQ_STOP_ALL=1`. No Fix run is spawned while it is on, and the supervisor stops.

**Extra check**
A check the queue waits for although no ruleset requires it, listed per repo in `extras/checks.sh`. A missing one is
pending, and a failed one stops the queue.
