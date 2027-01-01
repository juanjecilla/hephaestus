#!/bin/bash
# shellcheck disable=SC2034  # PROFILE, STATE, CACHE, LOCK are read by the scripts that source this file
# Shared by bin/mq and adapters/*/run.sh. Source it; it defines functions only.
#   load_profile NAME    sources ~/.config/mq/profiles/NAME.env (or $MQ_PROFILE_DIR) with every
#                        variable exported, and sets PROFILE, STATE, CACHE, LOCK; makes STATE
#                        owner-only (0700), or fails
#   take_lock            the profile lock (docs/adr/0002). Returns 1 after LOCK_WAIT seconds.
#                        Skips when MQ_LOCK_OWNER already holds it (a run calling mq).
#   release_lock         releases the lock (and its agent record), only if this shell still owns it
#                        and no agent it started is alive; else both stay and it returns 1
#   proc_start PID       the process's start time (`ps -o lstart`, C locale, spaces squeezed);
#                        empty when it is gone. A pid with another start time is another process.
#   _proc_is PID START   the identity check built on it (see there): lock owner, agent, queue
#   notify_user MSG      a line in $STATE/notify.log, then a desktop notification (osascript on
#                        macOS, notify-send elsewhere) when one exists; never fails
#   run_with_timeout S CMD…   runs CMD in a process group of its own; at S seconds sends TERM
#                        to the group, then KILL after MQ_KILL_GRACE seconds (30). Returns only
#                        once the whole group is gone, deadline or not. 124 only when the
#                        deadline fired; otherwise CMD's own status (an outside KILL stays 137).

load_profile() {
  local name="$1" dir="${MQ_PROFILE_DIR:-$HOME/.config/mq/profiles}"
  local f="$dir/$name.env"
  [ -r "$f" ] || { echo "mq: no profile $f (copy profiles/example.env there)" >&2; return 2; }
  set -a; # shellcheck disable=SC1090
  . "$f"; set +a
  PROFILE="$name"
  STATE="${MQ_STATE_HOME:-$HOME/.local/state/mq}/$name"
  CACHE="${MQ_CACHE_HOME:-$HOME/.cache/merge-queue-run}"
  LOCK="$STATE/run.lock"
  AGENT_REC="$STATE/run.agent"
  # Owner-only: the state holds answers, notes and the worktree edits recovery saves. A directory
  # that cannot be made 0700 and this user's, an existing one included, stops here.
  mkdir -p "$STATE" 2>/dev/null && chmod 700 "$STATE" 2>/dev/null && [ -O "$STATE" ] \
    || { echo "mq: cannot secure the state directory $STATE (owner-only, 0700)" >&2; return 2; }
}

proc_start() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//'; }

# _proc_is PID START: one identity check for every pid this skill records (the lock's owner, the
# agent's group leader, the queue). 0: PID is alive with that start time (an empty START, from an
# older record, checks the pid alone). 1: PID is gone, or is another process (a reused pid).
# 2: PID is alive but ps could not read its start time. A holder treats 2 as alive (unverifiable
# means held); anything that signals treats only 0 as the process it recorded.
_proc_is() {
  local now
  kill -0 "$1" 2>/dev/null || return 1
  [ -n "$2" ] || return 0
  now="$(proc_start "$1")"
  [ -n "$now" ] || return 2
  [ "$now" = "$2" ]
}

# The lock is a symlink whose target is the owner's token, `<pid>:<nonce>@<start>`, start being
# proc_start with `_` for its spaces. symlink(2) creates it and its content in one step, so there
# is never a lock without an owner. The nonce makes a token unique to one acquisition; the start
# time makes its pid an identity: a pid reused after a crash or a reboot is not the owner. A token
# with no `@` (an older copy's) checks its pid alone.
_lock_owner() { readlink "$LOCK" 2>/dev/null; }
_token_start() { case "$1" in *@*) local s="${1#*@}"; echo "${s//_/ }" ;; esac; }
_owner_alive() { _proc_is "${1%%:*}" "$(_token_start "$1")"; [ $? -ne 1 ]; }
# A token is alive while its owner is, or while the agent its owner started is: an adapter KILLed
# outside its trap leaves its agent running in a group of its own, still working in the worktree.
_token_alive() { _owner_alive "$1" || _agent_alive "$1"; }

# The agent record, $STATE/run.agent: `<token> <pgid> <start time>`, written by the agent's group
# leader itself before it execs the agent (_agent_leader), so no agent work happens unrecorded.
# _agent_alive TOKEN: the record names TOKEN and that group still has a process. A live leader must
# be the recorded one (_proc_is; else its pid was reused: the group is gone, since a pid is never
# reused while a group with its id exists). A group whose leader is gone cannot be checked that
# way and counts as alive: unverifiable means held, never signalled.
_agent_alive() {
  local t g s
  read -r t g s 2>/dev/null <"$AGENT_REC" || return 1
  [ "$t" = "$1" ] && [ -n "$g" ] || return 1
  kill -0 -- "-$g" 2>/dev/null || return 1
  _proc_is "$g" "$s"; [ $? -ne 1 ] || ! kill -0 "$g" 2>/dev/null
}
# _drop_agent_record TOKEN: removes the record if it names TOKEN, and never while that group is
# alive: then it returns 1 and the record stays. Every caller goes through this, so a live agent
# always keeps its record, and with it the lock (_token_alive).
_drop_agent_record() {
  local t
  read -r t _ 2>/dev/null <"$AGENT_REC" || return 0
  [ "$t" = "$1" ] || return 0
  _agent_alive "$1" && return 1
  rm -f "$AGENT_REC"
}

# $LOCK.break is the lock's mutex (a mkdir): whatever removes the lock or the agent record, and
# the agent's leader between its record and its start, holds it, so none of them can interleave.
# A mutex dir older than a minute belongs to a holder that died inside it, and is cleared.
_mutex_try() {
  mkdir "$LOCK.break" 2>/dev/null && return 0
  find "$LOCK.break" -maxdepth 0 -mmin +1 -exec rmdir {} \; 2>/dev/null
  return 1
}
# _mutex_enter: waits for the mutex, up to MQ_MUTEX_WAIT seconds (90, past the stale minute).
_mutex_enter() {
  local i
  for i in $(seq 1 $(( ${MQ_MUTEX_WAIT:-90} * 10 ))); do _mutex_try && return 0; sleep 0.1; done
  return 1
}
_mutex_leave() { rmdir "$LOCK.break" 2>/dev/null; return 0; }

# Removes the lock only if its owner is still TOKEN, the dead one the caller saw, and nothing it
# started is alive. Inside the mutex the owner is read again, so two contenders that saw the same
# dead owner cannot both remove: the second sees the first one's replacement and leaves it.
_break_stale() {
  local token="$1"
  _mutex_try || return 1   # another holder is at it: wait like any contender
  if [ "$(_lock_owner)" = "$token" ] && ! _token_alive "$token"; then
    _drop_agent_record "$token" && rm -f "$LOCK"
  fi
  _mutex_leave
}

take_lock() {
  TOOK_LOCK=
  if [ -n "${MQ_LOCK_OWNER:-}" ] && [ "$(_lock_owner)" = "$MQ_LOCK_OWNER" ]; then
    return 0
  fi
  local token waited=0 owner start
  start="$(proc_start $$)"
  token="$$:$(date +%s).$RANDOM$RANDOM@${start// /_}"
  until ln -sn "$token" "$LOCK" 2>/dev/null; do
    owner="$(_lock_owner)"
    if [ -n "$owner" ] && ! _token_alive "$owner"; then
      # A test barrier between seeing a dead owner and breaking its lock: touch <dir>/seen, then
      # wait (30 s at most) for <dir>/go, so a test can let another contender in at that point.
      if [ -n "${MQ_LOCK_BREAK_BARRIER:-}" ]; then
        touch "$MQ_LOCK_BREAK_BARRIER/seen"
        local _b; for _b in $(seq 1 300); do [ -e "$MQ_LOCK_BREAK_BARRIER/go" ] && break; sleep 0.1; done
      fi
      _break_stale "$owner" && continue
    fi
    [ "$waited" -ge "${LOCK_WAIT:-1800}" ] && return 1
    sleep 1; waited=$((waited + 1))
  done
  LOCK_TOKEN="$token"
  TOOK_LOCK=1
}

# The one way an owner lets go. Under the mutex: the lock goes only while it still names this
# shell's token and the agent record, if any, could be dropped (its group is gone). While the
# agent's group lives, lock and record both stay (returns 1); this shell is done with them, and
# the next contender breaks the lock once that group is gone (_break_stale).
release_lock() {
  [ -n "${TOOK_LOCK:-}" ] || return 0
  TOOK_LOCK=
  local rc=0
  _mutex_enter || return 1   # a stuck mutex: the lock stays, and goes stale with this shell
  if [ "$(_lock_owner)" = "${LOCK_TOKEN:-}" ]; then
    if _drop_agent_record "$LOCK_TOKEN"; then rm -f "$LOCK"; else rc=1; fi
  fi
  _mutex_leave
  return "$rc"
}

notify_user() {
  [ -n "${STATE:-}" ] && printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >>"$STATE/notify.log" 2>/dev/null
  if command -v osascript >/dev/null 2>&1; then
    osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Merge queue"' \
      -e 'end run' "$1" >/dev/null 2>&1 || true
  elif command -v notify-send >/dev/null 2>&1; then
    notify-send "Merge queue" "$1" >/dev/null 2>&1 || true
  fi
  return 0
}

# _agent_leader RECORD TOKEN LOCK CMD…: the agent's group leader, between its fork and CMD. Under
# the mutex, so no release or break interleaves: a live agent already recorded (an earlier attempt
# whose group outlived its caller) means no second one, and nothing is touched; else it writes
# `<token> <its pgid> <its start time>`, renamed into place so a reader never sees half of it,
# and starts CMD only while the lock still names TOKEN and that owner is alive. An owner KILLed
# before the record landed, or a lock released or broken meanwhile, means CMD never starts, and
# the record (this leader's own, nothing having run) goes.
_agent_leader() {
  local r="$1" t="$2" s ot; LOCK="$3"; AGENT_REC="$1"; shift 3
  _mutex_enter || exit 70
  if read -r ot _ 2>/dev/null <"$r" && _agent_alive "$ot"; then _mutex_leave; exit 70; fi
  s="$(proc_start $$)"
  if ! { printf '%s %s %s\n' "$t" "$$" "$s" >"$r.tmp.$$" && mv -f "$r.tmp.$$" "$r"; }; then
    rm -f "$r.tmp.$$"; _mutex_leave; exit 70
  fi
  if [ "$(_lock_owner)" != "$t" ] || ! _owner_alive "$t"; then rm -f "$r"; _mutex_leave; exit 70; fi
  _mutex_leave
  exec "$@"
}

# Not timeout(1): it returns as soon as the command it started exits, so a descendant that ignores
# TERM outlives it and keeps the worktree after the lock is released; and it reports an outside
# KILL as 137 like its own, so a crash would pass for a timeout.
run_with_timeout() { _timeout_fallback "$@"; }

# The command runs as the leader of its own process group (job control). The watcher signals that
# whole group at the deadline. Whenever the leader exits, the group is supervised until it is
# empty: TERM, then KILL after the grace, so no child it started outlives the call.
# With AGENT_RECORD and LOCK_TOKEN set (shell variables, not exported), the leader is
# _agent_leader: it records itself in the agent record before CMD runs.
_timeout_fallback() {
  local secs="$1"; shift
  local grace="${MQ_KILL_GRACE:-30}" flag pid watcher rc
  flag="$(mktemp)"
  set -m
  if [ -n "${AGENT_RECORD:-}" ] && [ -n "${LOCK_TOKEN:-}" ]; then
    # bash -c, so $$ is the leader's own pid (bash 3.2 has no BASHPID); it gets the functions it
    # needs by value, since nothing here is exported.
    bash -c "$(declare -f proc_start _proc_is _token_start _owner_alive _lock_owner _agent_alive \
      _mutex_try _mutex_enter _mutex_leave _agent_leader)
      _agent_leader \"\$@\"" _ "$AGENT_RECORD" "$LOCK_TOKEN" "$LOCK" "$@" & pid=$!
  else
    "$@" & pid=$!
  fi
  set +m
  (
    trap 'kill "$s" 2>/dev/null; exit 0' TERM
    sleep "$secs" & s=$!; wait "$s"
    echo 1 >"$flag"
    _end_group "$pid" "$grace"
  ) & watcher=$!
  wait "$pid"; rc=$?
  if [ -s "$flag" ]; then
    wait "$watcher" 2>/dev/null   # bounded by the grace: it ends once the group is gone
    rm -f "$flag"; return 124
  fi
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
  # The leader ended, but what it left running in its group goes too.
  kill -0 -- "-$pid" 2>/dev/null && _end_group "$pid" "$grace"
  if [ -s "$flag" ]; then rc=124; fi   # the deadline fired just as the leader exited
  rm -f "$flag"; return "$rc"
}

# _end_group PGID GRACE: TERM the group, wait up to GRACE seconds for it to empty, then KILL it.
_end_group() {
  kill -TERM -- "-$1" 2>/dev/null
  for _ in $(seq 1 "$2"); do kill -0 -- "-$1" 2>/dev/null || return 0; sleep 1; done
  kill -KILL -- "-$1" 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 -- "-$1" 2>/dev/null || return 0; sleep 0.2; done
  return 0
}
