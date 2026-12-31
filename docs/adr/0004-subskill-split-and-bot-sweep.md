# 0004. The merge-queue skill is a router over four subskills, and dependency bots get a daily sweep

## Context

The merge queue grew one skill: a 163-line `SKILL.md`, a 344-line `RUNBOOK.md`, a fixer agent pair and the
scripts. An agent that starts a queue, fixes a stop, decides a gate or sweeps the bot PRs had to load all of it
first, and the parts that change for each step (the run, the fix protocol, the gate, the bot sweep) were mixed
with the reference that does not change. The bot PRs were handled by one RUNBOOK row ("Done") that an event
run carried out by hand, with no code to check it, and the fixer agents had to be copied into `~/.claude/agents`
by a shell line that the README did not install with the rest.

## Decision

**A router and four subskills, one `bin/`.** `skills/coderabbit-merge-queue/SKILL.md` is an index of under
sixty lines: what it is, which subskill each step loads, the install line, and the Rules block. The subskills
are `merge-queue-run` (start, add, status, requeue, resume, the supervisor, windows, restart), `merge-queue-fix`
(the Fix-run protocol, the seven-line report, the round rules, Family and strikes, the Advice run, and the two
fixer agents, which move under `merge-queue-fix/agents/`), `merge-queue-preflight` (the gate, the Policy, the
pre-review lane) and `merge-queue-bots` (the dependency-bot sweep). Each subskill loads only what its step needs
and links to RUNBOOK.md for the rules. The scripts stay under the router's single `bin/`. Subskills name them by
path through `MQ_HOME`, the directory that holds the router.

**Install together.** `bin/mq-install` links the six skills (the router, the four subskills and
`coderabbit-pre-review`) and the fixer agents into `~/.claude/skills` and `~/.claude/agents`. It is a dry run
unless `--apply` is given. It never overwrites an existing entry: `--force` moves the entry to a backup folder
first. The skills reference each other by sibling path (the Fix run finds `coderabbit-pre-review` and the fixer
agent beside the router), so they install together or not at all. `mq start` freezes the fixer agents into the
run copy as `fix-agents/`, as it already freezes `pre-review/`.

**A daily bot sweep, `mq bots`.** `bin/mqbots` runs once a day (a launchd template is in
`launchd/`). It lists the open PRs into the base whose author is in the Policy's `bots.logins` and, one at a
time, re-reading the list after each merge:

- merges a PR only when its required checks all pass and it is approved (or `bots.merge_without_review` is set,
  for a review bot that skips bot authors), with `gh pr merge --squash`, never `--admin` or `--auto`;
- asks GitHub to update a PR that is BEHIND its base, and merges it on a later sweep once its checks pass;
- sends a red PR to the inbox, and with `bots.fix_run` first gives it a guarded Fix run (`adapters/claude/fix.sh --bot`)
  restricted to the bot's branch, at most twice;
- records one line per decision in `bots.log` and notifies on each merge, red PR and refused merge.

The sweep reuses the Fix run's guards rather than a second set: the same kill switch, the same fork check and the
same `mq verify-push`, with the author rule changed to `bots.logins` for bot runs (`GUARD_BOT=1`). A bot run does
not draft or ready the PR, because a bot PR draws no review, and records no status or strike.

## Consequences

- An agent loads the subskill for its step. The cost is that the step list lives in six places; RUNBOOK.md stays
  the one reference, and each subskill names the rows it depends on rather than copying them.
- The fixer agents are no longer in the router. A copy of the router alone (without `merge-queue-fix`) cannot run
  a Fix run: `fix.sh` refuses to start and logs `no-fixer-agent`. The installer and the
  README say to install every skill together.
- The sweep treats a PR with no required checks as green, as the queue's CI wait already does. A repository that
  wants a stricter bar must require a check in its ruleset. Not waiting for CI after `update-branch` is deliberate:
  the next sweep is the wait, and the sweep never sleeps.
- A bot Fix run is a second path into a PR's branch. It is limited to the bot's own branch, allows no protected
  path and carries no review. The brief names the failing check names as data, but it is still a model reading
  text a bot wrote; the guards are the defence, and `verify-push` is the check on what it pushed.
- Scoped out, filed as issues: the sweep does not wait for the checks after `update-branch` (#23); the window stamp
  is per repository while the review bot's limit can be per developer (#24); `mq-install` cannot uninstall, and a red
  bot PR's recipe is picked by check name (#25).
