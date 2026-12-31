# Harness adapters

The queue's logic lives in [RUNBOOK.md](../RUNBOOK.md) (markdown, any agent) and the scripts
(bash, gh, jq). An **adapter** is the thin part that starts one agent run for one event on one
harness. Only the Claude Code adapter ([claude/](claude/)) exists today.

## The contract

An adapter is an executable `adapters/<harness>/run.sh` that the queue calls as

```
run.sh <profile> <message>
```

where `<profile>` is a file in `~/.config/mq/profiles/` and `<message>` is the queue's notify
line (`STOP <pr>: <reason> (left: …)`, `Merge queue: all done`, `DIED: …`), or `answer` /
`manual` when `mq` or a person starts it. The adapter must:

1. **Load the profile and the state** (`bin/mqlib.sh`'s `load_profile`). State lives in
   `~/.local/state/mq/<profile>/`; never write anywhere else.
2. **Take the profile lock** (`take_lock` in `bin/mqlib.sh`, a `mkdir` lock) before it starts
   anything, and release it on exit. Two events must never run at once. A run that calls `mq`
   has `MQ_LOCK_OWNER` set so `mq` does not wait on its own lock. If the lock stays held past
   `LOCK_WAIT`, exit 75 and log the skip; do not run.
3. **Run `RUNBOOK.md` headless**, as the agent's instructions, with the event, the profile, the
   state path, the run copy and a worktree in the prompt. It must be a single non-interactive
   invocation that exits when the run is done.
4. **Not bypass permissions.** Use the harness's own allowlist and a mode in which anything not
   allowed is denied rather than asked. No "skip all permissions" flag, ever. Allow the build
   commands the profile names (`BUILD_ALLOW`), `gh`, `git`, `jq`, `mq` and the read tools, and
   nothing else. Give it no MCP servers and no ambient configuration.
5. **Choose the model from strikes** the way the Claude adapter does: a cheap model for the first
   stops on a PR, the strong one from the second, and BLOCKED from the third; a `needs-advice`
   on the cheap model runs once more on the strong one. The rule is in RUNBOOK.md ("Model and
   strikes"); an adapter for another harness keeps it, with that harness's model names.
6. **Bound the run in wall-clock time** (`MQ_RUN_TIMEOUT`). A timed-out run is BLOCKED, not retried.
7. **Log one line per run** to `runs.log`: `ts`, `event`, `pr`, `model`, `attempt`, `outcome`.
8. **Write BLOCKED for a person** when the run says `needs-user`, times out, fails, or runs out of
   escalation, and tell them (a notification). Leave the queue stopped.
9. **Return quickly to the queue** if it was started from a notify hook: launch the run detached,
   so the queue's own exit is not held up. The queue never waits for an agent.

The adapter must not restart the queue itself except through `mq start`, and must not change
the queue scripts, which are frozen per start in `~/.cache/merge-queue-run/`.

## Checklist for a new adapter

- [ ] `run.sh` loads the profile and takes the lock (use `bin/mqlib.sh`)
- [ ] the prompt is RUNBOOK.md plus the run's variables, and nothing about the harness
- [ ] the harness's allowlist, with no bypass mode
- [ ] model from strikes, with the escalation rules
- [ ] wall-clock timeout, one `runs.log` line, BLOCKED on failure
- [ ] tests in `extras/test/queue-test.sh` with a fake of the harness's CLI, like `fake-claude`:
      the right profile, event and model; the lock; a timeout; a run log line

## Claude Code

[claude/run.sh](claude/run.sh) runs `claude -p` with `--settings` pointing at a per-state copy
of [claude/settings.json](claude/settings.json) with the profile's `BUILD_ALLOW` added,
`--strict-mcp-config`, `--permission-mode dontAsk` and `--no-session-persistence`, from the
worktree. Its tests use `extras/test/fake-claude`.

## Fix runs (the supervisor)

The supervisor (`mq supervisor`) starts a second kind of run: a **Fix run** on one PR,
`adapters/<harness>/fix.sh [--preflight FILE] <profile> <pr>` (`mq fix`). Besides the rules above, a
Fix-run adapter must keep the guard set of [docs/adr/0002](../../../docs/adr/0002-supervisor-headless-guards.md)
and RUNBOOK.md "Guards":

- check the kill switch (`stop_all_set` in `bin/mqlib.sh`) before every spawn;
- refuse a fork PR and an author outside the Policy's `allow_logins` and the owner;
- give the agent the brief `bin/mqbrief` wrote, and nothing it read from GitHub itself;
- name the built-in tools, allow no network tools, limit the shell to git, read-only gh, issue
  creation, the PR's own review-comment endpoint and the build commands (never a generic `gh api`),
  and cap turns, budget and wall clock;
- refuse to start without a checkout to verify a push in;
- run the agent in an environment built from an allow-list, so no token passes;
- validate the final report with `bin/mqreport`, verify any push with `bin/mqverify --block`, and
  check that the PR is still open and nothing posted during the run mentions `@coderabbitai`, and
  record the outcome in `$MQ_RUN/pr/<pr>` and the inbox.

[claude/fix.sh](claude/fix.sh) does this with [claude/fix-settings.json](claude/fix-settings.json),
`--tools`, `--disallowedTools`, `--max-budget-usd`, `--max-turns` (when the CLI has it) and `env -i`.
Its tests are in `extras/test/supervisor-test.sh`. The guard prelude it shares with the Advice run (kill switch,
fork, author, open PR; the environment allow-list; the turn flag) is [claude/guard.sh](claude/guard.sh).

A **lane** Fix run is the same adapter with `--lane BRIEF` (docs/adr/0003): the lane's brief instead of
`bin/mqbrief`'s, the cheap model, drafts only (a PR that is no longer a draft is refused, never re-drafted), no
protected path allowed in its push, and the PR left `queued` afterwards. Its tests are in
`extras/test/lane-test.sh`.

## Advice runs (the supervisor)

`adapters/<harness>/advice.sh <profile> <pr>` (`mq advice`) answers the question a Fix run asked. Besides the
kill switch, fork and author checks, an Advice-run adapter must:

- give the agent read tools only: no shell, no file writes, no network tools, no MCP servers, and an
  environment with no token, with turn, budget and wall-clock caps;
- put the question in the prompt fenced as data, with the brief the Fix run had and the PR's notes;
- validate the answer with `bin/mqadvice` (`{scope, area, ruling}`) and fail closed: a malformed answer, a
  failed run, `scope: out` or an area in the Policy's `advice.block_areas` Blocks the PR;
- append an accepted ruling to `notes/<pr>.md` labelled as an agent's, and count every run toward
  `advice.max`.

[claude/advice.sh](claude/advice.sh) does this with [claude/advice-settings.json](claude/advice-settings.json),
[claude/advice-prompt.md](claude/advice-prompt.md), `--tools Read,Grep,Glob` and `--disallowedTools` for the rest.
Its tests are in `extras/test/lane-test.sh`.

