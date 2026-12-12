#!/bin/bash
# shellcheck disable=SC2034  # PROFILE, STATE, CACHE, LOCK are read by the scripts that source this file
# Shared by bin/mq and adapters/*/run.sh. Source it; it defines functions only.
#   load_profile NAME    sources ~/.config/mq/profiles/NAME.env (or $MQ_PROFILE_DIR) with every
#                        variable exported, and sets PROFILE, STATE, CACHE, LOCK
#   take_lock            mkdir-based lock per profile (macOS has no flock). Returns 1 after
#                        LOCK_WAIT seconds. A lock whose pid is gone is stale and is taken.
#                        Skips when MQ_LOCK_OWNER already holds it (a run calling mq).
#   release_lock         releases a lock this shell took
#   notify_user MSG      macOS notification when osascript exists; never fails
#   run_with_timeout S CMD…   timeout / gtimeout when present, else a bash fallback; 124 on timeout

load_profile() {
  local name="$1" dir="${MQ_PROFILE_DIR:-$HOME/.config/mq/profiles}"
  local f="$dir/$name.env"
  [ -r "$f" ] || { echo "mq: no profile $f (copy profiles/example.env there)" >&2; return 2; }
  set -a; # shellcheck disable=SC1090
  . "$f"; set +a
  PROFILE="$name"
  STATE="${MQ_STATE_HOME:-$HOME/.local/state/mq}/$name"
  CACHE="${MQ_CACHE_HOME:-$HOME/.cache/merge-queue-run}"
  LOCK="$STATE/lock"
  mkdir -p "$STATE"
}

take_lock() {
  TOOK_LOCK=
  if [ -n "${MQ_LOCK_OWNER:-}" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$MQ_LOCK_OWNER" ]; then
    return 0
  fi
  local waited=0
  until mkdir "$LOCK" 2>/dev/null; do
    if [ -f "$LOCK/pid" ] && ! kill -0 "$(cat "$LOCK/pid")" 2>/dev/null; then
      rm -rf "$LOCK"; continue
    fi
    [ "$waited" -ge "${LOCK_WAIT:-1800}" ] && return 1
    sleep 1; waited=$((waited + 1))
  done
  echo $$ >"$LOCK/pid"
  TOOK_LOCK=1
}

release_lock() {
  if [ -n "${TOOK_LOCK:-}" ]; then rm -rf "$LOCK"; TOOK_LOCK=; fi
}

notify_user() {
  command -v osascript >/dev/null 2>&1 || return 0
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Merge queue"' \
    -e 'end run' "$1" >/dev/null 2>&1 || true
}

run_with_timeout() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@"; return; fi
  if command -v gtimeout >/dev/null 2>&1; then gtimeout "$secs" "$@"; return; fi
  local flag; flag="$(mktemp)"
  "$@" & local pid=$!
  ( sleep "$secs" && echo 1 >"$flag" && kill "$pid" 2>/dev/null ) & local watcher=$!
  wait "$pid"; local rc=$?
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
  if [ -s "$flag" ]; then rm -f "$flag"; return 124; fi
  rm -f "$flag"; return "$rc"
}
