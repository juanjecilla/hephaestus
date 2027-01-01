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
2. **Take the profile lock** (`take_lock` in `bin/mqlib.sh`; the protocol is in
   [docs/adr/0002](../../../docs/adr/0002-profile-lock-and-queue-registration.md)) before it
   starts anything, and release it on exit. Two events must never run at once. A run that calls
   `mq` has `MQ_LOCK_OWNER` set to the lock's token so `mq` does not wait on its own lock. The
   agent's group leader records itself in `$STATE/run.agent` against that token before the agent
   starts (`run_with_timeout` with `AGENT_RECORD`), and `release_lock` keeps lock and record
   while that group lives, so the lock stays held while the agent lives even if the adapter, or
   the subshell supervising the agent, is KILLed. If
   the lock stays held past `LOCK_WAIT`, exit 75, log the skip and notify the person
   (`notify_user`): nothing else tells them the queue is still stopped. Do not run.
   Then **read the strikes and check the event** under the lock: an event whose record no
   longer matches (`status.sh` verdict, and for a stop the whole message against the record's
   `stop=` line followed by `(left: <remaining>)`) is stale, so log it, write a `STALE:` line and run
   nothing.
3. **Run `RUNBOOK.md` headless**, as the agent's instructions, with the event, the profile, the
   state path, the run copy and a worktree in the prompt. It must be a single non-interactive
   invocation that exits when the run is done.
4. **Not bypass permissions.** Use the harness's own allowlist and a mode in which anything not
   allowed is denied rather than asked. No "skip all permissions" flag, ever. Allow the build
   commands the profile names (`BUILD_ALLOW`, which must also cover `BUILD_CMD` and every
   `REGEN_*` recipe), `gh`, `git`, `jq`, `mq status` (never `mq start` or `mq add`) and the read
   tools, and nothing else. Give it no
   MCP servers and no ambient configuration: no user, project or local settings file, hook or
   allow rule may apply. Set `GH_REPO` to the profile's `REPO`.
5. **Choose the model from strikes** the way the Claude adapter does. A strike is an earlier
   first-attempt stop run on the same PR in `runs.log`; a line with `model=-` started no agent
   (BLOCKED, stale, an error before the start) and counts neither as a strike nor as the last
   model and outcome. The first and second stops on a PR
   (strikes 0 and 1) use the cheap model, the third (strike 2) the strong one, and the fourth
   (strike 3) is BLOCKED without a run. A PR whose last run returned `needs-advice` goes to the
   strong model, or to BLOCKED if that run already was the strong one. Within one event, of any
   type, a `needs-advice` on the cheap model runs once more (attempt 2) on the strong one. The
   rule is in RUNBOOK.md ("Model and strikes"); an adapter for another harness keeps it, with
   that harness's model names.
6. **Bound the run in wall-clock time** (`MQ_RUN_TIMEOUT`), and make the bound hold: TERM the
   run's whole process group, then KILL it after a grace (`MQ_KILL_GRACE`) if it is still there
   (`run_with_timeout` does both, and returns only once the whole group is gone, deadline or
   not). A timed-out run is BLOCKED, not retried. Report a timeout only when the deadline fired:
   a run KILLed from elsewhere (exit 137) is an error.
   Before the checkout, **recover what an earlier run left in the worktree**, following the
   table in `docs/adr/0002` ("Worktree recovery"): one planner decides every refusal before
   anything is written, one executor saves, aborts, resets and cleans in that order and stops at
   the first failure. When recovery cannot prove nothing is lost, it blocks the event and leaves
   the worktree as it was. The save, under `$STATE/interrupted/` and named in `state.md`: the
   branch, status, diff, staged (index) diff, untracked list and the untracked files themselves,
   and whatever obstructs a path that HEAD, or a tip an abort goes back to (a rebase's original
   branch tip, a cherry-pick or revert sequence's start), tracks and the index or the working
   tree lacks or retyped (a file or directory at it, or a file at a parent: an ignored one is in
   no other list, and the abort or the reset removes it). The obstructions of every tip are
   listed together and one inside another is copied once, as the outer path, whole.
   BLOCKED, with nothing changed: an autostash (`MERGE_AUTOSTASH`, `rebase-*/autostash`: an
   abort re-applies it and the reset would discard it); a tip that cannot be read; plain edits
   and new files in a worktree the person named (`MQ_WORKTREE`/`WORKTREE`), named and left
   alone; an unfinished operation with untracked files beside it in such a worktree. Otherwise a
   merge, cherry-pick, revert or rebase in progress (or unmerged paths) is aborted and the
   tracked files reset, in any worktree, and plain edits and new files are reset and cleaned in
   the adapter's own worktree. A save or an abort that fails is BLOCKED with nothing reset (the
   abort's stderr in `abort.err`). The checkout runs with `--no-overwrite-ignore`, so it never
   writes over an ignored file. The profile's `COPY_FILES` never count as leftovers; each is
   copied in with its directory, and a copy that fails is BLOCKED with no run.
   Export the event's inputs (`EVENT`, `MESSAGE`, `MODEL`, `PROFILE`, `STATE`, `RUN`,
   `WORKTREE`) to the run, as RUNBOOK.md's Inputs table says.
7. **Log one line per run** to `runs.log`: `ts`, `event`, `pr`, `model`, `attempt`, `outcome`.
8. **Write BLOCKED for a person** when the run says `needs-user`, times out, fails, leaves no
   report (none of the report, `BLOCKED:` or `STALE:` in its part of `state.md`), its worktree
   cannot be prepared, or it runs out of escalation, and tell them (`notify_user`: a line in
   `notify.log`, plus a desktop notification where one exists). Leave the queue stopped.
9. **Restart only after a run that succeeded.** Remove `$STATE/restart.steps` before each
   attempt and read the record's checksum. After the run, run `mq start <profile> <steps>` with
   the steps it wrote there only when it exited 0 with a report saying `ready-to-restart: yes`,
   every line is a step (`N`, `base:N`, `close:N:M`), the record is unchanged, no queue runs, and
   on a `stop` or `died` event each step is one the queue had left; a `done` event never restarts.
   Anything else starts nothing:
   move the file to `restart.steps.rejected` and say so in the BLOCKED line. A run that starts
   the queue itself and then times out would leave a queue merging behind a BLOCKED event.
10. **Return quickly to the queue** if it was started from a notify hook: launch the run detached,
   so the queue's own exit is not held up. The queue never waits for an agent.

The adapter must not restart the queue itself except through `mq start` (9), and must not change
the queue scripts, which are frozen per start in `~/.cache/merge-queue-run/`.

## Checklist for a new adapter

- [ ] `run.sh` loads the profile and takes the lock (use `bin/mqlib.sh`)
- [ ] the prompt is RUNBOOK.md plus the run's variables, and nothing about the harness
- [ ] the harness's allowlist, with no bypass mode
- [ ] model from strikes, with the escalation rules
- [ ] wall-clock timeout, one `runs.log` line, BLOCKED on failure
- [ ] the queue restarted by the adapter, from `restart.steps`, only after a run that succeeded
- [ ] tests in `extras/test/queue-test.sh` with a fake of the harness's CLI, like `fake-claude`:
      the right profile, event and model; the lock; a timeout; a run log line

## Claude Code

[claude/run.sh](claude/run.sh) runs `claude -p` with `--settings` pointing at a per-state copy
of [claude/settings.json](claude/settings.json) with the profile's `BUILD_ALLOW` added,
`--setting-sources ""` (so no user, project or local settings file is read),
`--strict-mcp-config`, `--permission-mode dontAsk` and `--no-session-persistence`, from the
worktree. It needs Claude Code 2.1.314 or later, the first that keeps the left-out settings
files out entirely, and blocks on an older one. Its tests use `extras/test/fake-claude`.
