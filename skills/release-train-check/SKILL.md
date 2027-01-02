---
name: release-train-check
description: Audit the last run of a staged GitHub Actions release train (cut, release candidate, Sunday promote, tag, back-merge, rollout ramp) read-only on the remote and report what worked, what was held and what is only noise. Use when the user says "check the release train", "did the last release work", "verify the release", or asks whether the weekly cut/promote/ramp ran as expected.
---

# Release train check

Read-only audit of a train that cuts a `release/X.Y.Z` branch, builds an RC,
promotes it internal → beta → production on a schedule, tags, back-merges and
ramps. It changes nothing on the remote. Locally it writes exactly two refs, the
tracking refs `refs/remotes/origin/main` and `refs/remotes/origin/develop`, by the
collector's fetch (which imports no tags and leaves `FETCH_HEAD` alone; the
objects that fetch downloads are the only other local write). It answers one question: *did every step of the
last cycle do what the docs say, and is anything silently stuck?*

**Invariants** (the collector keeps them, and so do the manual reads below):
every list read is either read to the end or says it is incomplete; a failed,
truncated or unparseable read is `?`, never empty and never clean; every ref is
fully qualified (`refs/remotes/origin/main`, not `origin/main`).

## Steps

1. **Read the contract first.** Find the repo's release doc (`docs/RELEASING.md`,
   an ADR on staged releases) and note the schedule, the gates, and which
   workflow does which step. Check against that, not against memory.
2. **Collect facts**: run `<skill-dir>/scripts/collect.sh [N]` from inside the
   audited repo, where `<skill-dir>` is the installed `release-train-check`
   skill directory (the repo itself does not contain the script). It prints
   recent runs of the train, RC, promote, release and ramp workflows, the
   release issues, `release-blocker` items, PRs into `release/*`, back-merges,
   whether `main` is fully in `develop`, GitHub releases, and each live release
   branch's head against its CI. Override workflow file names with
   `TRAIN_WF PROMOTE_WF RC_WF RELEASE_WF RAMP_WF` if the repo differs. The first
   line names the repository (from `origin`), and every `gh` query and the fetch
   go to that same repository. The manual `gh` commands below take
   `--repo <owner/name>` with that same name, so they read the same repository.
   A `(UNAVAILABLE: …)` line means that query failed; it does not mean the query
   returned nothing. An `(INCOMPLETE: …)` line means the query filled its window
   (older matches may exist), so "none found" in that section is not proven.
   The back-merge and GitHub release sections are the newest 3 and 5 by design,
   and say so in their headers.
3. **Read the decisions, not just the colours.** A green run can still have held
   everything. Save logs to a scratchpad
   (`gh run view <id> --repo <owner/name> --log > file 2> file.err`) and grep
   them; do not paste raw logs, they are huge and noisy. Check the command's exit
   status before grepping: a failed read leaves the file empty or partial, and a
   grep that finds nothing in it proves nothing. On a failure the row is `?`
   with the first line of `file.err`. Look for:
   - promote: the per-version line (`1.7.0: done (production)`), `held`, the
     reason posted on the release issue;
   - release/tag job: tag pushed, `##[warning]`/`##[error]`, a branch "already
     deleted" notice (fine);
   - ramp: `Production <code> is now inProgress at <fraction>`;
   - RC: which store steps ran and which printed `skipped` / `not set`.
4. **Cross-check the release issue markers** (`gh issue view N --repo <owner/name> --json body,comments`,
   so the comment bodies are in the output; gh pages through every comment for
   `--json comments`, and a failed call is `?`): each stage should read
   done/current/pending consistent with the dates, with a comment from the
   release bot for every promotion. A marker that says "current" for a
   step that logged "skipped" is stale, say so.
5. **Check outcomes, not only runs**: GitHub Release exists with the expected
   assets, back-merge PR merged,
   `git rev-list --count refs/remotes/origin/develop..refs/remotes/origin/main`
   is 0 (fully qualified: a local branch named `origin/main` would otherwise
   stand in for the tracking ref), no open `release-blocker`, no PR still open into a live release branch,
   release branch head equals the RC's commit and its CI is green.
6. **Check what shipped for config the build depends on**: for secrets or flags
   the build bakes in, read the RC's build env in the log (empty value = not
   configured). A feature merged "dark behind a flag" that is also unconfigured
   cannot be switched on remotely.
7. **Crash gate**: list unresolved crash-tracker issues first seen on the new RC.
   Sentry:
   `sentry-cli issues list --project <project> --query 'is:unresolved firstRelease:<rc-release>'`,
   with `<rc-release>` the release name the RC build reports. It reads at most
   `--pages` pages of 100 (default 5): a result that fills them (500 rows by
   default) is truncated, so the gate is `?`, not clean; narrow the query or
   raise `--pages`. Then the events API for the `release` tag, followed through
   every `cursor` page until `results="false"`; a read that stops early, or any
   failed `sentry-cli` or API call, is `?` with its error. Distinguish a new
   crash from an old issue recurring.

## Report

Terse table, one row per step with ✓/✗/`?` and a number or run id. `?` means
unknown: the collector printed `(UNAVAILABLE: …)` or `(INCOMPLETE: …)` for that
step, or a manual read (a log, a release issue, the crash tracker) failed or was
truncated. The row carries that failure text, the command's error included. An
unavailable or incomplete read is never ✓ or ✗. Then a short
"not failures" list (noise that looks like failure) and a "to decide" list.
Separate the three clearly:

- **Failed**: a step did not do what the doc says.
- **Held**: a gate stopped it, on purpose, with a reason on the issue.
- **Noise**: failures that are not the train (see below).

## Noise that looks like failure

- The RC workflow triggers on pushes to any branch that edits the workflow; those
  runs on `feat/*` branches fail with zero jobs. Filter to `release/*`,
  `hotfix/*` (the collector does).
- A late scheduled cron is noise only if it still meets the deadline the release
  doc states. Read that deadline first: a run that starts after it breaks the
  contract, even when it did not cut twice. Either way, check the run did not
  cut twice.
- "branch already deleted" in the tag job: expected.
- A release issue marker that still says a store step is "current" when that
  store has no credentials: stale marker, not a failed run.

## Proposed follow-ups

The audit changes nothing on the remote, so it does not file issues. List each unresolved
problem in the report as a proposed follow-up (a title and a one-line reason).
Create an issue only after the user approves that specific one. If the repo is
public, describe the engineering gap only: no project refs, no key names beyond
what the public workflows already show, no owner-setup checklists.
