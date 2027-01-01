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
  `<pid>:<nonce>@<start>`, `<start>` being the owner's start time (`proc_start`, `_` for its
  spaces). `ln -s` is one `symlink(2)` call, so the lock and its owner appear together: there is
  no ownerless state to recover. The nonce makes a token unique to one acquisition; the start
  time makes the pid an **identity**, so a pid that a crash or a reboot handed to another process
  is not the owner. A token without `@` (an older copy's) checks its pid alone, so old and new
  copies still read each other's locks.
- **One identity check**, `_proc_is PID START` in `mqlib.sh`, serves the lock's owner, the agent's
  group leader and `mq`'s queue record: alive with that start time; gone or another start time
  is not the process. When `ps` cannot read a live pid's start time, a holder counts it as alive
  (unverifiable means held) and anything that signals counts it as not proven.
- **Acquire**: `ln -sn <token> run.lock`. On failure, read the owner. A live owner means wait (one
  second, up to `LOCK_WAIT`, then fail).
- **Break a stale lock** (its owner is gone and no agent it started lives) only under the lock's
  mutex, `run.lock.break` (a `mkdir`). Inside it, read the owner **again** and remove the lock
  only if it is still the dead token the contender saw. A contender that saw the same dead owner but comes second finds the
  first contender's live token and leaves it. Acquisition itself never removes anything.
- The mutex is held for a few milliseconds by whatever removes the lock or the agent record
  (a breaker, a release) and by the agent's leader between writing its record and starting the
  agent, so none of them interleave. A mutex directory older than a minute belongs to a holder
  that died inside it and is removed. The residual risk is a holder paused for more than a minute
  inside it, which we accept.
- **Release** (`release_lock`, the only way an owner lets go, its EXIT trap included) removes the
  lock only if its target is still this shell's token **and** the agent record naming that token
  can be dropped. Only a breaker removes someone else's lock, and only when that owner is dead,
  so a live owner's check and `rm` cannot be split by a replacement.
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
- **A live agent keeps its record, and the record keeps the lock.** `_drop_agent_record`, which
  every caller goes through, removes the record only when it names the caller's token and that
  group is gone. So an adapter whose EXIT trap runs while the agent lives (it was TERMed, or an
  outside KILL ended only the subshell supervising the agent) releases nothing: the lock and the
  record stay, the adapter BLOCKs instead of starting another attempt, and the next event waits
  until the group is gone and then breaks the lock as stale. The leader, under the mutex, also
  refuses to start while a live agent is already recorded, so a single record always names the
  one agent that may be running.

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
| Process identity | A recorded process is a pid **and** its start time, checked in one place; a reused pid is never the owner, the agent or the queue. Unverifiable (`ps` fails on a live pid) means held for a lock, not proven for a signal. | `mqlib.sh` `proc_start`, `_proc_is` |
| Lock ownership | The lock is free only when its owner is gone (by identity) **and** no agent group recorded against its token is alive (or unverifiable). Nothing removes a live owner's lock; only its owner or a breaker, under the mutex `run.lock.break`, removes it. | `mqlib.sh` `_token_alive`, `_break_stale`, `release_lock` |
| Lock ownership | The agent's group is recorded by its own leader before the agent runs, under the mutex; the leader starts the agent only while the lock still names its token and that owner is alive, and never while another recorded agent lives. The record is removed only by the token it names and only once that group is gone (`_drop_agent_record`), and while it stays no release removes the lock, whoever calls it (normal exit, EXIT trap after a signal, an interrupted supervisor). | `_agent_leader`, `_drop_agent_record`, `release_lock`, `run.sh` |
| Saved before an abort or a reset | Before any abort and before `reset --hard`: branch, status, diff against HEAD, the staged diff, every untracked file's contents, and whatever obstructs a path a restore target tracks that the index or the working tree lacks or retyped: a file or directory at that path, or a file at one of its parents (ignored ones included). The restore targets are HEAD and every tip an abort goes back to (`rebase-*/orig-head`, `sequencer/head`); one that cannot be read, a failed save, or a failed abort, aborts and resets nothing. Other ignored files are never written by the abort or the reset. | `run.sh` `restore_targets`, `save_worktree`, `recover_worktree` |
| Worktree setup | Every `COPY_FILES` file that exists in `REPO_DIR` is in the worktree before a run starts, its directory created; a copy that fails is BLOCKED with no run. | `run.sh` `setup_worktree` |
| Saved before a checkout | The checkout never writes over an ignored file (`--no-overwrite-ignore`); a refusal is BLOCKED with the file in place. A person's worktree is never reset for plain edits. | `run.sh` `setup_worktree` |
| Verified before a launch | The frozen run copy is whole (the copy exited 0 and the queue scripts, the adapter and `mq` are there and executable) before anything is published: no `queue.steps`, `run.path` or `notify.cmd`, and no queue, for an incomplete copy; the copy is removed and the record says stopped. | `mq` `launch` |
| A stop names its PR | A queue step that fails always leaves a STOP line naming its PR: a worker that died without one gets `STOP <pr>: worker died without a stop line`, so the adapter handles it as a stop on that PR, never as a manual event. | `fullqueue.sh` |
| Verified before a kill | A recorded queue pid is signalled only while it is alive with the recorded start time, or, dead, through its own group. A reused pid is never signalled. | `status.sh`, `mq` `queue_alive`, `reap_dead_queue` |
| Verified before a resolve | No `@coderabbitai resolve` while a CodeRabbit root comment has no reply; a count that could not be read is an error, never 0. The runbook adds: each reply really answers its finding, and the review body has none open. Every review and comment list is read over all its pages (GitHub answers 30 a page, oldest first); a read that failed is unknown, never clean: `queue.sh` stops instead of merging on it, and the runbook blocks instead of resolving. | `extras/unanswered.sh`, `queue.sh` `api_all`, `fullreview.sh`, `RUNBOOK.md` Reading the findings, Before a resolve |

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
- The tests exercise each part deterministically: two contenders on one dead owner (held at a barrier
  between seeing it and breaking it, `MQ_LOCK_BREAK_BARRIER`, until the other holds the lock), release after a takeover, a dead
  breaker, a lock whose pid now belongs to another process, a release (and an adapter whose
  supervising subshell was KILLed) while the agent's group lives, two `mq start`s against a
  queue slow to register, a queue that dies before it registers, and a queue whose child's death
  would run its failure branch.
