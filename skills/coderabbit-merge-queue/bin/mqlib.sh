#!/bin/bash
# shellcheck disable=SC2034  # PROFILE, STATE, CACHE, LOCK are read by the scripts that source this file
# Shared by bin/mq and adapters/*/run.sh. Source it; it defines functions only.
#   load_profile NAME    sources ~/.config/mq/profiles/NAME.env (or $MQ_PROFILE_DIR) with every
#                        variable exported, and sets PROFILE, STATE, CACHE, LOCK
#   take_lock            the profile lock (docs/adr/0002). Returns 1 after LOCK_WAIT seconds.
#                        Skips when MQ_LOCK_OWNER already holds it (a run calling mq).
#   release_lock         releases the lock (and its agent record), only if this shell still owns it
#   proc_start PID       the process's start time (`ps -o lstart`, C locale, spaces squeezed);
#                        empty when it is gone. A pid with another start time is another process.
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
  mkdir -p "$STATE"
}

proc_start() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//'; }

# The lock is a symlink whose target is the owner's token, `<pid>:<nonce>`. symlink(2) creates
# it and its content in one step, so there is never a lock without an owner. The nonce makes a
# token unique to one acquisition, so a reused pid never passes for an old owner.
_lock_owner() { readlink "$LOCK" 2>/dev/null; }
# A token is alive while its pid is, or while the agent its owner started is: an adapter KILLed
# outside its trap leaves its agent running in a group of its own, still working in the worktree.
_token_alive() { kill -0 "${1%%:*}" 2>/dev/null || _agent_alive "$1"; }

# The agent record, $STATE/run.agent: `<token> <pgid> <start time>`, written by the agent's group
# leader itself before it execs the agent (_timeout_fallback with AGENT_RECORD set), so no agent
# work happens unrecorded. _agent_alive TOKEN: the record names TOKEN and that group still has a
# process. A live leader must have the recorded start time (else its pid was reused: the group is
# gone, since a pid is never reused while a group with its id exists). A group whose leader is gone
# cannot be checked that way and counts as alive: unverifiable means held, never signalled.
_agent_alive() {
  local t g s
  read -r t g s 2>/dev/null <"$AGENT_REC" || return 1
  [ "$t" = "$1" ] && [ -n "$g" ] || return 1
  kill -0 -- "-$g" 2>/dev/null || return 1
  if kill -0 "$g" 2>/dev/null && [ "$(proc_start "$g")" != "$s" ]; then return 1; fi
  return 0
}
# _drop_agent_record TOKEN: removes the record only if it names TOKEN.
_drop_agent_record() {
  local t
  read -r t _ 2>/dev/null <"$AGENT_REC" || return 0
  [ "$t" = "$1" ] && rm -f "$AGENT_REC"
  return 0
}

# Removes the lock only if its owner is still TOKEN, the dead one the caller saw. Breakers take
# $LOCK.break first and check again inside it, so two contenders that saw the same dead owner
# cannot both remove: the second sees the first one's replacement and leaves it. A break dir
# older than a minute belongs to a breaker that died inside it, and is cleared.
_break_stale() {
  local token="$1" brk="$LOCK.break"
  if ! mkdir "$brk" 2>/dev/null; then
    find "$brk" -maxdepth 0 -mmin +1 -exec rmdir {} \; 2>/dev/null
    return 1   # another breaker is at it: wait like any contender
  fi
  if [ "$(_lock_owner)" = "$token" ] && ! _token_alive "$token"; then
    _drop_agent_record "$token"; rm -f "$LOCK"
  fi
  rmdir "$brk" 2>/dev/null
  return 0
}

take_lock() {
  TOOK_LOCK=
  if [ -n "${MQ_LOCK_OWNER:-}" ] && [ "$(_lock_owner)" = "$MQ_LOCK_OWNER" ]; then
    return 0
  fi
  local token waited=0 owner
  token="$$:$(date +%s).$RANDOM$RANDOM"
  until ln -sn "$token" "$LOCK" 2>/dev/null; do
    owner="$(_lock_owner)"
    if [ -n "$owner" ] && ! _token_alive "$owner"; then
      # Tests widen the window between seeing a dead owner and breaking its lock.
      [ -n "${MQ_LOCK_BREAK_PAUSE:-}" ] && sleep "$MQ_LOCK_BREAK_PAUSE"
      _break_stale "$owner" && continue
    fi
    [ "$waited" -ge "${LOCK_WAIT:-1800}" ] && return 1
    sleep 1; waited=$((waited + 1))
  done
  LOCK_TOKEN="$token"
  TOOK_LOCK=1
}

# Nobody else removes a lock whose owner is alive, so the check and the rm cannot be split by
# a replacement.
release_lock() {
  if [ -n "${TOOK_LOCK:-}" ]; then
    if [ "$(_lock_owner)" = "${LOCK_TOKEN:-}" ]; then _drop_agent_record "$LOCK_TOKEN"; rm -f "$LOCK"; fi
    TOOK_LOCK=
  fi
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

# Not timeout(1): it returns as soon as the command it started exits, so a descendant that ignores
# TERM outlives it and keeps the worktree after the lock is released; and it reports an outside
# KILL as 137 like its own, so a crash would pass for a timeout.
run_with_timeout() { _timeout_fallback "$@"; }

# The command runs as the leader of its own process group (job control). The watcher signals that
# whole group at the deadline. Whenever the leader exits, the group is supervised until it is
# empty: TERM, then KILL after the grace, so no child it started outlives the call.
# With AGENT_RECORD and LOCK_TOKEN set (shell variables, not exported), the leader first writes
# the agent record (`<token> <its pid> <its start time>`, see _agent_alive), then execs CMD.
_timeout_fallback() {
  local secs="$1"; shift
  local grace="${MQ_KILL_GRACE:-30}" flag pid watcher rc
  flag="$(mktemp)"
  set -m
  if [ -n "${AGENT_RECORD:-}" ] && [ -n "${LOCK_TOKEN:-}" ]; then
    # bash -c: $$ is the leader's own pid there (bash 3.2 has no BASHPID). The record is
    # renamed into place, so a reader never sees half of it. Then the lock's owner must still be
    # alive: one KILLed before the record landed may have had its lock broken already (a breaker
    # checks the pid, then the record; this checks them the other way round), so the agent does
    # not start, and the record goes.
    bash -c 'r=$1 t=$2; shift 2
      s="$(LC_ALL=C ps -o lstart= -p $$ 2>/dev/null | tr -s " " | sed "s/^ //; s/ \$//")"
      printf "%s %s %s\n" "$t" "$$" "$s" >"$r.tmp.$$" && mv -f "$r.tmp.$$" "$r" || exit 70
      if ! kill -0 "${t%%:*}" 2>/dev/null; then
        read -r rt _ 2>/dev/null <"$r" && [ "$rt" = "$t" ] && rm -f "$r"
        exit 70
      fi
      exec "$@"' _ "$AGENT_RECORD" "$LOCK_TOKEN" "$@" & pid=$!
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
