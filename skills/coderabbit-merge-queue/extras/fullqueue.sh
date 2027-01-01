#!/bin/bash
# One sequential merge queue. Each step is one of:
#   N              run PR N through chain.sh (wait a window, review, merge on approval + required checks)
#   base:N         retarget stacked PR N to the default branch (no-op if GitHub already did)
#   close:N:M      close PR N as superseded by M (after M merged)
# Stops at the first failure and prints `REMAINING: …`, so a restart is that one line.
D="$(cd "$(dirname "$0")" && pwd)"
# Only a tracked background task wakes the session when the queue stops. A `nohup … &` start
# returns at once and its STOP fires nothing (a queue sat stopped for hours that way).
# The documented start line sets QUEUE_TRACKED=1; QUEUE_DETACHED_OK=1 is the deliberate opt-out.
if [ "${QUEUE_TRACKED:-}" != 1 ] && [ "${QUEUE_DETACHED_OK:-}" != 1 ]; then
  echo "refusing to start: run this as a background command (run_in_background: true) with QUEUE_TRACKED=1," >&2
  echo "never nohup/& (its STOP would fire no notification). QUEUE_DETACHED_OK=1 overrides on purpose." >&2
  exit 2
fi
# What this process printed, so the exit record can name the STOP line.
EXIT_FILE="${QUEUE_EXIT_FILE:-$D/last-exit}"
# The running record goes first, before any network call: `mq start` waits for this pid to show
# up here before it lets anything else look at the queue (docs/adr/0002). `started` is this
# process's start time, normalized as status.sh and mqlib.sh's proc_start read it: a pid that
# shows another start time later (reused, after a reboot) is not this queue and is never signalled.
started="$(LC_ALL=C ps -o lstart= -p $$ 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//')"
# A record that cannot be written leaves `mq start` and status.sh blind: stop before any gh call.
if ! printf 'status=running\npid=%s\nstarted=%s\nat=%s\n' "$$" "$started" "$(date -u +%FT%TZ)" >"$EXIT_FILE"; then
  echo "refusing to start: the queue record $EXIT_FILE cannot be written" >&2
  exit 1
fi
R="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
BASE="${BASE_BRANCH:-$(gh repo view "$R" --json defaultBranchRef -q .defaultBranchRef.name)}"
# Every gh call below, and the ones chain.sh/nextpr.sh/fullreview.sh make, goes to R.
export REPO="$R" GH_REPO="$R"
# listprs.py reads the same base: without it, it would assume `develop` and list nothing on a `main` repo.
export BASE_BRANCH="$BASE"
steps=("$@")
LOG="$(mktemp)"; trap 'rm -f "$LOG" "$LOG.pids"' EXIT
set -o pipefail
say() { echo "$*" | tee -a "$LOG"; }
# A final record that cannot be written sends no notification: the hook's run would read a record
# that does not back the message and find it stale. The queue exits 1 with the reason on stderr
# instead. The record is written to a temporary file beside it and renamed over it, so a failed
# write (a read-only directory, a full disk) leaves the `running` record whole, and under mq the
# watchdog then sees its pid gone and reports DIED. Only a state directory that vanished leaves no
# record: then the exit code and stderr are all that remain (a tracked background queue still
# wakes its session on the exit).
record_exit() { # status remaining
  local tmp="$EXIT_FILE.$$.tmp"
  if ! { printf 'status=%s\npid=%s\nat=%s\nstop=%s\nremaining=%s\n' "$1" "$$" "$(date -u +%FT%TZ)" \
    "$(grep '^STOP' "$LOG" | tail -1)" "$2" >"$tmp" && mv -f "$tmp" "$EXIT_FILE"; }; then
    rm -f "$tmp" 2>/dev/null
    echo "the queue record $EXIT_FILE could not be written (status=$1, remaining: ${2:-none}); no notification was sent" >&2
    exit 1
  fi
  notify "$1" "$2"
}
# A detached queue fires no task notification, so tell the person ourselves.
# QUEUE_NOTIFY_CMD runs under bash with the message as $1 (unset: macOS notification if osascript exists); a failing hook never changes the exit code.
notify() { # status remaining
  local msg; if [ "$1" = "done" ]; then msg="Merge queue: all done"; else
    msg="$(grep '^STOP' "$LOG" | tail -1) (left: $2)"; fi
  if [ "${QUEUE_NOTIFY_CMD+set}" ]; then   # set, even empty, wins; empty switches it off
    [ -n "$QUEUE_NOTIFY_CMD" ] && { bash -c "$QUEUE_NOTIFY_CMD" _ "$msg" >/dev/null 2>&1 || true; }
  elif command -v osascript >/dev/null 2>&1; then
    osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Merge queue"' \
      -e 'end run' "$msg" >/dev/null 2>&1 || true
  fi
  return 0
}
# A sleeping Mac stalls every wait and can swallow the stop banner; hold it awake while this process lives.
CAFF=""
if [ "${QUEUE_NO_CAFFEINATE:-}" != 1 ] && command -v caffeinate >/dev/null 2>&1; then
  caffeinate -i -w "$$" >/dev/null 2>&1 &
  CAFF=$!
fi
# A failed step can leave a process behind: fullreview.sh killed while its `gh pr merge` runs. The
# orphan is reparented, so no child walk finds it, but it stays in the queue's process group (mq
# starts every queue as a group leader). No stop is published while one lives (docs/adr/0002
# "Stopping a failed step"): it may be the merge a restart would replay. step_left fills LEFT with
# the group's pids other than this process and caffeinate (pgrep writes to a file: a $(…) subshell
# would list itself, and macOS bash 3.2 has no BASHPID). A queue that does not lead its group (run
# by hand) can only see its own descendants: the accepted residual in the ADR.
LEADER=0; [ "$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')" = "$$" ] && LEADER=1
step_left() {
  local p rc
  if [ "$LEADER" = 1 ]; then pgrep -g "$$" >"$LOG.pids" 2>/dev/null; else pgrep -P "$$" >"$LOG.pids" 2>/dev/null; fi
  rc=$?; [ "$rc" -le 1 ] || return 1
  LEFT=""
  while read -r p; do
    [ "$p" = "$$" ] || [ "$p" = "$CAFF" ] || LEFT="$LEFT $p"
  done <"$LOG.pids"
  LEFT="${LEFT# }"
}
# step_gone: waits QUEUE_STEP_EXIT_WAIT seconds (30) for the step's leftovers to finish (a merge
# GitHub is running), then freezes, TERMs and after QUEUE_STEP_STOP_WAIT (10) KILLs them; fails
# while any is still there, or when the group cannot be listed.
step_gone() {
  local i p
  for i in $(seq 1 $(( ${QUEUE_STEP_EXIT_WAIT:-30} * 10 ))); do
    step_left || return 1; [ -z "$LEFT" ] && return 0; sleep 0.1
  done
  step_left || return 1; [ -z "$LEFT" ] && return 0
  for p in $LEFT; do kill -STOP "$p" 2>/dev/null; done
  for p in $LEFT; do kill -TERM "$p" 2>/dev/null; done
  for p in $LEFT; do kill -CONT "$p" 2>/dev/null; done
  for i in $(seq 1 $(( ${QUEUE_STEP_STOP_WAIT:-10} * 10 ))); do
    step_left || return 1; [ -z "$LEFT" ] && return 0; sleep 0.1
  done
  for p in $LEFT; do kill -KILL "$p" 2>/dev/null; done
  for i in 1 2 3 4 5 6 7 8 9 10; do step_left || return 1; [ -z "$LEFT" ] && return 0; sleep 0.2; done
  : "$i"; return 1
}
# AUTO_REFILL=1: when the list runs out, ask listprs.py for the PRs opened meanwhile (minus holds in
# $HOLDS and everything this process already ran) and carry on; the queue is done only when none is left.
# Giving no steps with AUTO_REFILL=1 starts from the open PRs.
# A list that could not be read is no empty list: finishing on it would report DONE with PRs still open.
PROCESSED=","
list_prs() { # [--skip N,…]: sets LISTED to the steps, or prints a STOP, records it and exits 1
  if ! LISTED="$("$D/listprs.py" "$@" 2>/dev/null)"; then
    say "STOP list: could not list the open PRs (AUTO_REFILL; nothing is lost)"; say "REMAINING: "
    record_exit stopped ""; exit 1
  fi
}
if [ "${AUTO_REFILL:-}" = 1 ] && [ ${#steps[@]} = 0 ]; then
  list_prs; read -r -a steps <<<"$LISTED"
fi
while :; do
for i in "${!steps[@]}"; do
  s=${steps[$i]}
  case "$s" in *[!0-9]*) ;; *) PROCESSED="$PROCESSED$s,";; esac
  case "$s" in
    base:*)
      n=${s#base:}
      # GitHub retargets a stacked PR by itself when its base branch is deleted on merge.
      # It does so seconds after the merge, so a check made right after can still see the old base
      # and the edit then collides with GitHub's ("A pull request already exists").
      base_of() { gh pr view "$n" --repo "$R" --json baseRefName -q .baseRefName; }
      if [ "$(base_of)" = "$BASE" ]; then
        say "already on $BASE: $n"
      elif gh pr edit "$n" --repo "$R" --base "$BASE" >/dev/null 2>&1; then
        say "retargeted $n"
      else
        sleep "${RETARGET_WAIT:-15}"
        [ "$(base_of)" = "$BASE" ] && say "already on $BASE: $n (GitHub retargeted it)" \
          || { say "STOP $n: could not retarget onto $BASE"; false; }
      fi ;;
    close:*)
      IFS=: read -r _ n m <<<"$s"
      # A PR closed by hand (or by an earlier queue) is done too.
      if [ "$(gh pr view "$n" --repo "$R" --json state -q .state 2>/dev/null)" = CLOSED ] \
        || gh pr close "$n" --repo "$R" --comment "Superseded by #$m." >/dev/null; then
        say "closed $n"
      else
        say "STOP $n: could not close (superseded by #$m)"; false
      fi ;;
    *) "$D/chain.sh" "$s" | tee -a "$LOG" ;;
  esac || {
    # Nothing of the failed step may outlive the stop. One that will not go gets no exit record
    # and no notification: the running record stays, and under mq the watchdog reaps the group
    # and reports DIED, or tells the person it would not stop (and starts no run).
    if ! step_gone; then
      echo "step $s failed and its processes did not stop (pids: ${LEFT:-unlisted}); no stop was recorded or notified, the record stays running" | tee -a "$LOG" >&2
      exit 1
    fi
    # A worker KILLed or crashed before its STOP line (chain.sh, nextpr.sh, fullreview.sh) would
    # leave a record with no stop, which the adapter reads as a manual event with no PR. Name the
    # step's PR instead. Any STOP in the log is this step's: the queue stops at the first failure.
    grep -q '^STOP' "$LOG" || { n="${s#base:}"; n="${n#close:}"; say "STOP ${n%%:*}: worker died without a stop line"; }
    say "REMAINING: ${steps[*]:$i}"; record_exit stopped "${steps[*]:$i}"; exit 1
  }
done
if [ "${AUTO_REFILL:-}" = 1 ]; then
  say "list empty: looking for new PRs"
  sk="${PROCESSED#,}"; sk="${sk%,}"
  list_prs --skip "$sk"; fresh="$LISTED"
  if [ -n "$fresh" ]; then say "new PRs: $fresh"; read -r -a steps <<<"$fresh"; continue; fi
fi
break
done
say "all done"
record_exit "done" ""
