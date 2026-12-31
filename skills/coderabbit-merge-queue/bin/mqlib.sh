#!/bin/bash
# shellcheck disable=SC2034  # PROFILE, STATE, CACHE, LOCK are read by the scripts that source this file
# Shared by bin/mq and adapters/*/run.sh. Source it; it defines functions only.
#   load_profile NAME    sources ~/.config/mq/profiles/NAME.env (or $MQ_PROFILE_DIR) with every
#                        variable exported, and sets PROFILE, STATE, CACHE, LOCK
#   take_lock            the profile lock (docs/adr/0002). Returns 1 after LOCK_WAIT seconds.
#                        Skips when MQ_LOCK_OWNER already holds it (a run calling mq).
#   release_lock         releases the lock, only if this shell still owns it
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
  mkdir -p "$STATE"
}

# The lock is a symlink whose target is the owner's token, `<pid>:<nonce>`. symlink(2) creates
# it and its content in one step, so there is never a lock without an owner. The nonce makes a
# token unique to one acquisition, so a reused pid never passes for an old owner.
_lock_owner() { readlink "$LOCK" 2>/dev/null; }
_token_alive() { kill -0 "${1%%:*}" 2>/dev/null; }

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
  if [ "$(_lock_owner)" = "$token" ] && ! _token_alive "$token"; then rm -f "$LOCK"; fi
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
    [ "$(_lock_owner)" = "${LOCK_TOKEN:-}" ] && rm -f "$LOCK"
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
_timeout_fallback() {
  local secs="$1"; shift
  local grace="${MQ_KILL_GRACE:-30}" flag pid watcher rc
  flag="$(mktemp)"
  set -m
  "$@" & pid=$!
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
