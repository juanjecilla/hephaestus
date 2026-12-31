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

# ---- Supervisor state (bin/mqsupervisor, bin/mqbrief, adapters/claude/fix.sh) --------------------------------
#   run_dir              the profile's persistent run directory, MQ_RUN (default $STATE/run): order, pr/, briefs/,
#                        inbox/, notes/, reports/, held, STOP_ALL. It survives restarts; the frozen skill copy does not.
#   repo_stamp           the per-repository review-window stamp file (epoch of the last review request). Shared by
#                        every profile on the same REPO, since CodeRabbit's limit is per repository.
#   dir_lock DIR / dir_unlock DIR   a short mkdir lock (stale when its pid is gone); 1 after DIR_LOCK_WAIT seconds
#   pget N KEY / pset N KEY VALUE   one PR's state, key=value lines in $MQ_RUN/pr/N (pnum: as an integer, else 0)
#   notify_event MSG     QUEUE_NOTIFY_CMD (run as bash -c "$cmd" _ "$MSG") when set, else notify_user
#   stop_all_set         0 when the kill switch is on ($MQ_RUN/STOP_ALL or MQ_STOP_ALL=1)

run_dir() {
  MQ_RUN="${MQ_RUN:-$STATE/run}"
  mkdir -p "$MQ_RUN/pr" "$MQ_RUN/briefs" "$MQ_RUN/inbox" "$MQ_RUN/notes" "$MQ_RUN/reports"
  printf '%s' "$MQ_RUN"
}

repo_stamp() {
  local d="${MQ_STAMP_DIR:-${MQ_STATE_HOME:-$HOME/.local/state/mq}/stamps}"
  mkdir -p "$d"
  printf '%s/%s' "$d" "$(printf '%s' "${REPO:?REPO is not set}" | tr '/' '_')"
}

dir_lock() {
  local waited=0
  until mkdir "$1" 2>/dev/null; do
    if [ -f "$1/pid" ] && ! kill -0 "$(cat "$1/pid" 2>/dev/null)" 2>/dev/null; then rm -rf "$1"; continue; fi
    [ "$waited" -ge "${DIR_LOCK_WAIT:-60}" ] && return 1
    sleep 1; waited=$((waited + 1))
  done
  echo $$ >"$1/pid"
}

dir_unlock() { rm -rf "$1"; }

pget() {
  local f="$MQ_RUN/pr/$1"
  [ -r "$f" ] || return 0
  sed -n "s/^$2=//p" "$f" | tail -1
}

pnum() { # N KEY: the value as an integer; a missing or non-numeric value is 0
  local v; v="$(pget "$1" "$2")"
  if [[ "$v" =~ ^[0-9]+$ ]]; then printf '%s' "$v"; else printf 0; fi
}

pset() {
  local f="$MQ_RUN/pr/$1" t
  t="$(mktemp "$MQ_RUN/pr/.$1.XXXXXX")"
  if [ -r "$f" ]; then grep -v "^$2=" "$f" >"$t"; fi
  printf '%s=%s\n' "$2" "$3" >>"$t"
  mv "$t" "$f"
}

notify_event() {
  if [ -n "${QUEUE_NOTIFY_CMD:-}" ]; then
    bash -c "$QUEUE_NOTIFY_CMD" _ "$1" >/dev/null 2>&1 || echo "mq: the notify command failed for: $1" >&2
  else
    notify_user "$1"
  fi
}

stop_all_set() {
  [ "${MQ_STOP_ALL:-0}" = 1 ] || [ -e "${MQ_RUN:-$STATE/run}/STOP_ALL" ]
}

# write_inbox N KIND QUESTION OPTIONS...: the PR pauses until `mq resume N` after a ruling in notes/N.md.
write_inbox() {
  local n="$1" kind="$2" q="$3" f; shift 3
  f="$MQ_RUN/inbox/$n.md"
  {
    printf '# PR #%s: %s\n\n' "$n" "$kind"
    printf 'at: %s\n\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '%s\n\n' "$q"
    if [ $# -gt 0 ]; then
      printf 'Options:\n'
      local o; for o in "$@"; do printf -- '- %s\n' "$o"; done
      printf '\n'
    fi
    printf 'Answer: write the ruling in %s, then run: mq resume %s\n' "$MQ_RUN/notes/$n.md" "$n"
  } >"$f"
  pset "$n" status "$kind"
  notify_event "Merge queue ${PROFILE:-}: PR #$n $kind: $q"
}

# fetch_review_data N DIR: every page of the PR's reviews, inline comments and conversation comments, as
# DIR/{reviews,comments,issues}.json (lists). 1 when any read fails: a failed read is never an empty history.
fetch_review_data() {
  local n="$1" d="$2" e path name
  for e in "pulls/$n/reviews reviews" "pulls/$n/comments comments" "issues/$n/comments issues"; do
    path="${e%% *}"; name="${e##* }"
    gh api "repos/$REPO/$path" --paginate --jq '.[]' >"$d/$name.raw" 2>"$d/$name.err" || return 1
    jq -s . "$d/$name.raw" >"$d/$name.json" 2>>"$d/$name.err" || return 1
  done
}

# policy_file: the Policy the supervisor applies, from the base branch (never a PR's head), cached in $MQ_RUN.
# MQ_POLICY names a file instead. Prints the path; 1 when GitHub failed and nothing was cached.
policy_file() {
  if [ -n "${MQ_POLICY:-}" ]; then printf '%s' "$MQ_POLICY"; return 0; fi
  local f="$MQ_RUN/policy.yml" out err rc
  err="$(mktemp)"
  out="$(gh api "repos/$REPO/contents/.merge-queue/config.yml?ref=${BASE_BRANCH:-main}" --jq '.content // ""' 2>"$err")"; rc=$?
  if [ "$rc" -ne 0 ]; then
    if grep -qiE 'not found|404' "$err"; then : >"$f"; rm -f "$err"; printf '%s' "$f"; return 0; fi
    rm -f "$err"
    [ -e "$f" ] && { printf '%s' "$f"; return 0; }
    return 1
  fi
  rm -f "$err"
  out="$(printf '%s' "$out" | tr -d '\n')"
  { printf '%s' "$out" | base64 -d 2>/dev/null || printf '%s' "$out" | base64 -D; } >"$f.new" && mv "$f.new" "$f"
  printf '%s' "$f"
}

# trusted_logins POLICY: the logins whose comments may reach a brief, one per line: reviewer_logins (default the
# CodeRabbit and Sourcery bots), allow_logins, and the repository's owner.
trusted_logins() {
  local mqp="$SKILL/bin/mqpolicy"
  "$mqp" --file "$1" list reviewer_logins --default '' | grep . \
    || printf '%s\n' 'coderabbitai[bot]' 'sourcery-ai[bot]'
  "$mqp" --file "$1" list allow_logins --default ''
  printf '%s\n' "${REPO%%/*}"
}
