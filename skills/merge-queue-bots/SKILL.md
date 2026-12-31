---
name: merge-queue-bots
description: The daily sweep that merges dependency-bot PRs (Dependabot, Renovate) into the base branch, one at a time, only when their required checks are green and they are approved, with a guarded Fix run or an inbox entry for red ones. Use when setting up or running the bot sweep, when a bot PR sits red or behind, or when wiring the sweep to launchd.
---

# merge-queue-bots

The review bot skips bot-authored PRs, so the queue never merges them. This sweep does, deterministically, once a day.
Set `MQ_HOME` to the `coderabbit-merge-queue` directory. The script is `bin/mqbots`; the rules are its header.

## Run it

```bash
"$MQ_HOME/bin/mq" bots -p myrepo          # one sweep, foreground; exit 0 when it ran
cat ~/.local/state/mq/myrepo/run/bots.log # one line per PR decision
```

Scheduling: [launchd/com.example.mq-bots.plist.template](../coderabbit-merge-queue/launchd/com.example.mq-bots.plist.template)
runs it daily. Copy it to `~/Library/LaunchAgents/`, replace the placeholders, `launchctl load` it.

## What a sweep does

For each open PR into the base whose author is in `bots.logins` (default `dependabot[bot]`), in list order, one at a
time; after each merge the list is read again and every PR is looked at once more:

1. Re-read the PR. Draft, fork or not open: skipped. Author not in `bots.logins`: refused, no merge.
2. **BEHIND** the base: `gh pr update-branch`. The checks rerun; the merge waits for a later sweep.
3. **A required check red**: an inbox entry (`$MQ_RUN/inbox/N.md`, once) and a notification. With `bots.fix_run: true`
   a guarded Fix run first (`adapters/claude/fix.sh --bot`), restricted to the bot's branch, at most twice per PR. Its
   brief names the failing checks and the Profile's regeneration recipe (`REGEN_YARN_LOCK` for a lockfile check,
   `REGEN_LICENSES` for a license check). The fix is verified like any push: the bot branch only, no protected path.
4. **A required check pending**, or **not approved** (unless `bots.merge_without_review: true`): left alone.
5. **Green and approved**: `gh pr merge N --squash`. Never `--admin`, never `--auto`.

Each decision is one line in `bots.log` (`ts`, `pr`, `outcome`, detail). A notification follows each merge, red PR,
refused merge or failed update. Outcomes: `merged`, `updated`, `red`, `fix-run`, `pending`, `awaiting-review`,
`refused`, `merge-refused`, `skipped`, `github`, `killed`.

## Policy keys

In `.merge-queue/config.yml` (read from the base branch; see [policy.example.yml](../coderabbit-merge-queue/policy.example.yml)):

| Key | Default | Meaning |
|---|---|---|
| `bots.logins` | `["dependabot[bot]"]` | whose PRs the sweep may merge, by exact login |
| `bots.merge_without_review` | `false` | merge a green bot PR without an approval; only where the review bot skips bot authors and no approval will come |
| `bots.fix_run` | `false` | a red bot PR gets a guarded Fix run (twice at most) before the inbox |

The Profile's `BOT_PRS` only decides whether the queue's done step runs the sweep (`merge-when-green`) or skips it (`ignore`). `mq bots` itself reads only the Policy, so an explicit `mq bots` run applies the Policy either way.

## Limits

- A required check with no reported result counts as green, as the queue's CI wait does; a repository that wants
  a stricter bar should require the check in its ruleset.
- The sweep does not wait for CI after `update-branch`; the next sweep merges it once the checks are green.
- The kill switch (`mq stop-all`) stops the sweep before its next action, and stops a Fix run before it spawns.

## Rules

- Never merge with a red or pending required check, without an approval (unless the Policy says so), with `--admin`, or a PR whose author is not in `bots.logins`.
- The sweep never comments on a PR and never marks one ready.
