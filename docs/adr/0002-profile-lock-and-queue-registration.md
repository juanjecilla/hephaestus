# 0002. The profile lock, queue registration and stopping a queue

## Context

ADR 0001 made every Stop a fresh agent Run, and a profile lock serialises those Runs and `mq`. The
first version of that lock was a `mkdir` directory with a `pid` file in it, and it had three holes:

- **Stale recovery could delete a live lock.** Two contenders that read the same dead pid both ran
  `rm -rf`: the first one recreated the lock, and the second then removed it, so two Runs worked
  in the same worktree and state at once.
- **An interrupted acquisition was never recovered.** A process that died between `mkdir` and
  writing `pid` left a directory with no owner, which nothing treated as stale.
- **Release did not check ownership**, so a shell whose lock had been taken over removed the new
  owner's.

`mq start` had a fourth: it released the lock as soon as the queue was forked, before the queue
had written its `running` record. A second `mq start` could take the lock in that gap, read the
previous `DONE` or `STOPPED` record and launch a second queue over the same `queue.steps`,
`queue.log` and `last-exit`. A queue that died in that gap left nothing for the watchdog to see.

And `mq add` stopped a queue by killing its children first. A `fullqueue.sh` that saw its
`chain.sh` die ran its failure branch, rewrote `last-exit` and fired the notify hook before its own
signal arrived, which started an agent Run nobody asked for.

## Decision

### The lock

- The lock is a **symlink**, `$STATE/run.lock`, whose target is the owner's **token**,
  `<pid>:<nonce>`. `ln -s` is one `symlink(2)` call, so the lock and its owner appear together:
  there is no ownerless state to recover. The nonce makes a token unique to one acquisition.
- **Acquire**: `ln -sn <token> run.lock`. On failure, read the owner. A live owner means wait (one
  second, up to `LOCK_WAIT`, then fail).
- **Break a stale lock** (its pid is gone) only under a breaker sub-lock, `run.lock.break` (a
  `mkdir`). Inside it, read the owner **again** and remove the lock only if it is still the dead
  token the contender saw. A contender that saw the same dead owner but comes second finds the
  first contender's live token and leaves it. Acquisition itself never removes anything.
- A breaker holds `run.lock.break` for a few milliseconds. A break directory older than a minute
  belongs to a breaker that died inside it and is removed. The residual risk is a breaker paused
  for more than a minute between its two reads, which we accept.
- **Release** removes the lock only if its target is still this shell's token. Only a breaker
  removes someone else's lock, and only when that owner is dead, so a live owner's check and
  `rm` cannot be split by a replacement.
- **Re-entry**: a Run exports `MQ_LOCK_OWNER=<token>`, and a `take_lock` whose lock already
  carries that token returns at once. This is how the `mq` a Run calls avoids waiting on its own
  lock.
- **The agent keeps the lock too.** The agent runs in a process group of its own, so a KILL of
  the adapter alone (no EXIT trap runs) leaves it working in the worktree. Before the agent
  starts, its group leader writes `$STATE/run.agent`: `<token> <pgid> <start time>`. A token is
  alive while its pid is **or** while that record names it and the group still has a process, so
  the next event waits for the agent instead of starting a second one on the same worktree. The
  token itself never changes (re-entry and release compare it exactly). A live leader with
  another start time is a reused pid, and the group is gone; a group whose leader is gone cannot
  be checked that way and counts as alive: unverifiable means held, and nothing signals it. The
  dead adapter's `run_with_timeout` watcher is a separate process and still ends the agent at its
  deadline; if that watcher died too, the waiters skip after `LOCK_WAIT` and notify the person.
  Release and a breaker remove the record only when it names their token.

### Registration

`mq start` and `mq add` keep the lock until the new queue is **registered**:

1. `launch` appends a `--- mq queue <time> <run copy>: <steps>` marker to `queue.log`, writes
   `queue.steps` and `run.path`, and forks `fullqueue.sh`. `env` and `nohup` both exec, so `$!`
   is the queue's own pid. The fork runs under job control (`set -m`; macOS has no `setsid`), so
   the queue leads a process group of its own whose id is that pid, and so does its watchdog. An
   agent run that calls `mq start` has its own group ended when it exits (`run_with_timeout`);
   the queue it started is not in it.
2. `fullqueue.sh` writes `status=running` with `pid=$$` first, before any network call. Its exit
   records carry `pid=` too.
3. `launch` waits, up to `MQ_START_WAIT` seconds (30), for `last-exit` to carry that pid. A
   record with it, `running` or already finished, means registered. A queue that dies first, or
   stays silent past the wait (it is then stopped), fails the start: `mq` writes a `stopped`
   record saying the queue did not start and exits 1. The watchdog starts only after a
   registration, so it never watches a queue that was never there.
4. Only then does `mq` release the lock. Any later `mq start` sees `RUNNING` and refuses.

The running record also carries `started=`, the queue's start time (`ps -o lstart`, C locale,
spaces squeezed, the same in `fullqueue.sh`, `status.sh` and `mqlib.sh`'s `proc_start`). A pid
that is alive with another start time (a reboot, or a long-dead queue, freed it) is not the
queue: `status.sh` says `DIED`, `mq add` signals nothing, the watchdog reports `DIED`, and the
reap below leaves it alone. A record without `started=` (an older frozen copy) falls back to the
pid alone. Accepted residual risk: a `ps` that fails on a live queue reads it as `DIED`, so a
`mq start` then would run a second queue beside it; it never makes anything signal a process.

Before step 1, a record that says `running` for a pid that is gone (`DIED`) is **reaped**: the
dead queue's root is gone, but workers in its group (`chain.sh`, `queue.sh`) may still merge.
`mq` freezes, TERMs and if need be KILLs the recorded pid's group and confirms it is empty; if
it will not empty, the start fails and nothing new runs beside it. The watchdog does the same,
under the lock, before it sends `DIED`. Only the recorded pid's group is signalled, and only
for a dead `running` record: a queue that wrote its own exit is left alone. Accepted residual
risk: after a reboot, a group whose id equals the dead pid but whose leader has already exited
would be signalled; a start time cannot be checked for a leader that is gone.

### Invariants

| Area | Invariant | Where |
|---|---|---|
| Lock ownership | The lock is free only when its owner's pid is gone **and** no agent group recorded against its token is alive (or unverifiable). Nothing removes a live owner's lock; only its owner or a breaker under `run.lock.break` removes it. | `mqlib.sh` `_token_alive`, `_break_stale`, `release_lock` |
| Lock ownership | The agent's group is recorded by its own leader before the agent runs, and the leader then starts the agent only if the lock's owner is still alive (a breaker reads pid then record, the leader record then pid); the record is removed only once that group is gone, or by the token it names. | `_timeout_fallback`, `run.sh` |
| Saved before a reset | Before `reset --hard`: branch, status, diff against HEAD, the staged diff, every untracked file's contents, and whatever sits at a path HEAD tracks but the index deleted (ignored files included). A failed save, or a failed abort, resets nothing. Other ignored files are never written by the reset. | `run.sh` `save_worktree`, `recover_worktree` |
| Saved before a checkout | The checkout never writes over an ignored file (`--no-overwrite-ignore`); a refusal is BLOCKED with the file in place. A person's worktree is never reset for plain edits. | `run.sh` `setup_worktree` |
| Verified before a kill | A recorded queue pid is signalled only while it is alive with the recorded start time, or, dead, through its own group. A reused pid is never signalled. | `status.sh`, `mq` `queue_alive`, `reap_dead_queue` |
| Verified before a resolve | No `@coderabbitai resolve` while a CodeRabbit root comment has no reply; a count that could not be read is an error, never 0. The runbook adds: each reply really answers its finding, and the review body has none open. | `extras/unanswered.sh`, `queue.sh`, `fullreview.sh`, `RUNBOOK.md` Before a resolve |

### Stopping a queue (`mq add`)

1. Write a `stopped` record **without a pid** first, so the old queue's watchdog stands down
   instead of reporting the death it is about to see.
2. Freeze the tree top-down: `SIGSTOP` each process, then list its children. A stopped process
   cannot fork or react, so no failure branch can run while its children die.
3. Queue `SIGTERM` to every frozen process, then `SIGCONT` them. The pending `TERM`'s default
   action ends each one before it runs any more of its own code. Wait for the root to go
   (`MQ_STOP_WAIT`, 10 s), then `SIGKILL` whatever is left. Then the queue's group is stopped
   the same way, for what left the tree when its parent died.
4. Only now read the pending steps, so a PR that merged while the queue was stopping counts as
   done. Progress is read from `queue.log` **after the last marker**: a line from an earlier
   queue proves nothing about this one, and a log with no marker counts nothing as done.
5. A merge can still land without its `merged N` line (a queue killed between the merge and the
   echo). `nextpr.sh` checks the PR's state first and reports a merged PR as `merged N` without
   touching it, so listing it again is harmless on every restart path.

## Consequences

- An old frozen copy that still uses the `mkdir` lock at `$STATE/lock` does not exclude a new one.
  Start no new queue while a queue from before this change is running on the same profile.
- The tests exercise each part deterministically: two contenders on one dead owner (with a pause
  between seeing it and breaking it, `MQ_LOCK_BREAK_PAUSE`), release after a takeover, a dead
  breaker, two `mq start`s against a queue slow to register, a queue that dies before it
  registers, and a queue whose child's death would run its failure branch.
