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
  exit record (`RUNNING`, `DONE`, `STOPPED`, `DIED`). `nextpr.sh`,
  `fullreview.sh` and `chain.sh` do one PR; `checks.sh` is the CI wait (required
  checks plus the extra checks); `rounds.sh` counts CodeRabbit's rounds;
  `stacks.sh` finds stacked PRs; `listprs.py` lists the open PRs in merge order.
- [agents/](agents/): two fixer agents (`merge-queue-fixer`, and the `-opus`
  upgrade) for a session that orchestrates the queue itself; see **Fixers**.
- [GLOSSARY.md](GLOSSARY.md): the terms (Window, Step, Stop, Run, Strike,
  Profile, Policy, Preflight, Blocked, Stack, Round, Round cap, Reviewed push,
  Family, Supervisor, Skip-ahead, Brief, Fix run, Lane, Advice run, Inbox, Kill switch, Extra check).
- [policy.example.yml](policy.example.yml): the schema of a repository's
  Policy, `.merge-queue/config.yml`; [bin/mqpolicy](bin/mqpolicy) reads it.
  [bin/preflight](bin/preflight) is the gate before a review is requested.
- [bin/mq](bin/mq): the CLI that starts a queue, adds to it, shows its status
  and answers a BLOCKED question. `mq supervisor` runs the queue with no agent
  between Stops: skip-ahead at a per-repository window, guarded headless Fix
  runs (`mq fix`), their briefs (`mq brief`), push checks (`mq verify-push`)
  and the inbox (`mq resume`, `mq requeue`, `mq hold`, `mq stop-all`). It also
  runs the pre-review lane on the next queued drafts (`mq lane`) and a read-only
  Advice run when a Fix run asks a question (`mq advice`). See RUNBOOK.md
  "Supervisor", "Lane", "Advice run", "Guards" and "Inbox", and docs/adr/0002 and 0003. It runs a queue from a frozen copy of this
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

Run the scripts from this skill directory, or from a copy under `~/.cache`,
never from `/tmp` or a session scratchpad: temp-directory cleaners delete files
nothing has opened for a few days, and a queue sleeping through review windows
for days lost `nextpr.sh` that way. Do not edit a script while a queue runs
it. Run each queue from its own frozen copy, and edit the originals here:

```bash
RUN=~/.cache/merge-queue-run/$(basename "$PWD")-$(date +%Y%m%d-%H%M%S)
mkdir -p "$RUN" && cp queue.sh extras/*.sh "$RUN"/ && cd "$RUN"
```

Use `bin/mq start <profile> <steps>` instead when you want a notification and
an agent run on every stop (see "Merge queue: usage" in the repo README). On a
`STOP` line, follow [RUNBOOK.md](RUNBOOK.md) from the top.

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

## Policy, Profile and Preflight

The **Profile** (`profiles/example.env`, kept in `~/.config/mq/profiles/`) is one
machine's settings for running the queue. The **Policy** (`.merge-queue/config.yml`,
committed; schema in [policy.example.yml](policy.example.yml)) is the
repository's rules, the same for everyone. `bin/mqpolicy get KEY [--default V]`
and `bin/mqpolicy list KEY` read it with python3's standard library and jq (no
yq, no PyYAML), inside a documented YAML subset; anything outside it is refused,
not guessed. Each key in the example says whether something reads it yet.

**Preflight** (`bin/preflight PR`) is a deterministic gate run before a review
is requested. It prints `PASS|WARN|FAIL <check>: <text>` lines and exits 1 on
any FAIL: a conflict, a failing required check ("CI failing before review"),
an unanswered root CodeRabbit comment, a PR body missing a template heading, an
author outside `allow_logins`, a failed GitHub read; it warns on `Closes #N`
into a non-default base, size, several areas and protected paths. Then it runs
the [coderabbit-pre-review](../coderabbit-pre-review/SKILL.md) skill's
`prereview` over the PR's diff in `PREFLIGHT_GIT_DIR` (fetching the head into the
object store; the working tree is not touched). It reads the Policy from the
PR's **base** branch, so a PR cannot loosen its own gate. It is read-only unless
given `--draft-on-fail`.

`nextpr.sh` runs it after the round-cap check and before marking the PR ready
when `MQ_PREFLIGHT=1` (off by default for now). A FAIL stops with
`STOP N: preflight failed: <first FAIL> (no review spent)`. `mq start` freezes
the pre-review skill into the run copy, so a running queue finds it there.

## Fixers

A STOP is fixed by a **fresh** fixer, never a resumed one: a resumed fixer
re-reads its whole history on every turn. The fixer owns one PR's fix and
returns a fixed report (`pr`, `pushed`, `replies`, `issues`, `ready-to-restart`,
`needs-advice`, `needs-user`); the orchestrator alone starts and stops queue
processes. Rounds 1 to 5 (`fix_all_through_round`) fix every valid finding;
later rounds follow RUNBOOK.md's Round cap table. Under the supervisor a fixer
is a guarded Fix run that never mentions `@coderabbitai`. Fixers never wait for CI or a review. `merge-queue-fixer` runs on a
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

It also runs `extras/test/policy-preflight-test.sh` (mqpolicy, preflight and
the `MQ_PREFLIGHT` hook), `extras/test/supervisor-test.sh` (the supervisor, the
brief, the Fix-run guards, verify-push against local git repos, the inbox), `extras/test/lane-test.sh` (the lane,
Sourcery, the Advice run) and the pre-review skill's `test/prereview-test.sh`,
and adds their counts. `extras/test/queue-test.sh` runs every script with every pause set to zero. The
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
  tests, not yet against a real queue.
