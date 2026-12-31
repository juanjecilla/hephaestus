#!/bin/bash
# Claude Code adapter: one event-driven run of RUNBOOK.md, headless (see ../README.md).
#   run.sh <profile> <message>      message: a STOP or done line from the queue, `answer`, or `manual`
# Chooses the model from strikes, runs `claude -p` in a worktree under a wall-clock timeout,
# logs one line to runs.log, and writes BLOCKED to state.md when a person has to decide.
# Never bypasses permissions: the allowlist is settings.json plus the profile's BUILD_ALLOW, and
# no other settings file is read (--setting-sources "", Claude Code 2.1.314 or later).
set -u
ADIR="$(cd "$(dirname "$0")" && pwd)"
RUN="$(cd "$ADIR/../.." && pwd)"
# shellcheck source=../../bin/mqlib.sh disable=SC1091
. "$RUN/bin/mqlib.sh"

CLAUDE_MIN_VERSION=2.1.314

[ $# -ge 1 ] || { echo "usage: run.sh <profile> [message]" >&2; exit 2; }
load_profile "$1" || exit 2
MSG="${2:-manual}"
PR=""
if [ "$MSG" = answer ]; then EVENT=answer
elif [ "$MSG" = manual ]; then EVENT=manual
elif [[ $MSG == STOP* ]]; then EVENT=stop; PR="$(sed -n 's/^STOP \([0-9][0-9]*\):.*/\1/p' <<<"$MSG")"
elif [[ $MSG == DIED* ]]; then EVENT=died
elif [[ $MSG == "Merge queue:"* ]]; then EVENT="done"
else EVENT=manual; fi
RUNS="$STATE/runs.log"
STATE_MD="$STATE/state.md"
touch "$STATE_MD" "$RUNS"

stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log_run() { # attempt model outcome
  printf 'ts=%s event=%s pr=%s model=%s attempt=%s outcome=%s\n' \
    "$(stamp)" "$EVENT" "$PR" "$2" "$1" "$3" >>"$RUNS"
}
block() { # text: write BLOCKED for a person, tell them, and stop
  printf '\nBLOCKED: %s\n' "$1" >>"$STATE_MD"
  notify_user "Merge queue $PROFILE is blocked: $1"
}

# Only one run per profile at a time: a second event waits for the first (LOCK_WAIT).
unset MQ_LOCK_OWNER
if ! take_lock; then
  echo "run.sh: the $PROFILE lock is held; $EVENT skipped" >&2
  printf 'ts=%s event=%s pr=%s model=- attempt=0 outcome=skipped-locked\n' "$(stamp)" "$EVENT" "$PR" >>"$RUNS"
  # The adapter is the only one who would tell the person: a silent skip leaves the queue stopped.
  notify_user "Merge queue $PROFILE: an earlier run held the lock past ${LOCK_WAIT:-1800}s, so this $EVENT was not handled ($MSG). See mq status $PROFILE."
  exit 75
fi
trap release_lock EXIT
export MQ_LOCK_OWNER="$LOCK_TOKEN"

# A queue event that the record no longer describes (a later queue started, or stopped on another
# PR) is stale: note it and run nothing. The queue writes its record before it notifies.
stale_reason() {
  local verdict stop left
  verdict="$("$RUN/extras/status.sh" "$STATE/last-exit" 2>/dev/null | head -1)"
  stop="$(sed -n 's/^stop=//p' "$STATE/last-exit" 2>/dev/null | head -1)"
  left="$(sed -n 's/^remaining=//p' "$STATE/last-exit" 2>/dev/null | head -1)"
  case "$EVENT" in
    # The queue's message is exactly the record's stop line plus " (left: <remaining>)". The
    # whole of it must match: a delayed stop on the same PR and reason, from a queue started with
    # other steps, would otherwise restart those steps.
    stop) [[ $verdict == STOPPED* ]] && [ -n "$stop" ] && [ "$MSG" = "$stop (left: $left)" ] && return 1
          echo "the record says '${verdict:-none}' (${stop:-no stop line} (left: $left)), not this stop" ;;
    died) [[ $verdict == DIED* ]] && return 1; echo "the record says '${verdict:-none}', not DIED" ;;
    done) [[ $verdict == DONE* ]] && return 1; echo "the record says '${verdict:-none}', not DONE" ;;
    *) return 1 ;;
  esac
}
if why="$(stale_reason)"; then
  printf '\n## %s %s %s\n\nSTALE: %s; %s. Nothing was run.\n' "$(stamp)" "$EVENT" "${PR:--}" "$MSG" "$why" >>"$STATE_MD"
  log_run 0 - stale
  exit 0
fi

# Strikes: earlier stop runs on this PR (first attempts only, so an escalation is one strike).
# Only lines that ran an agent count: `model=-` marks an event that ran none (BLOCKED, stale,
# an error before the start), which is neither a strike nor the last model and outcome.
# Read under the lock, so an event that waited for another run sees that run's strike.
strikes=0; last_model=""; last_outcome=""
if [ "$EVENT" = stop ] && [ -n "$PR" ]; then
  ran="$(grep -E "event=stop pr=$PR model=[^ ]+ attempt=[1-9]" "$RUNS" | grep -v ' model=- ' || true)"
  strikes=$(grep -c ' attempt=1 ' <<<"$ran" || true)
  last=$(tail -1 <<<"$ran")
  if [ -n "$last" ]; then
    last_model=$(sed -n 's/.* model=\([^ ]*\) .*/\1/p' <<<"$last")
    last_outcome=$(sed -n 's/.* outcome=\([^ ]*\)$/\1/p' <<<"$last")
  fi
fi
CHEAP="${MQ_MODEL_CHEAP:-haiku}"; STRONG="${MQ_MODEL_STRONG:-opus}"

# choose_model ATTEMPT: prints the model, or BLOCKED. A second attempt (the cheap model said
# needs-advice) is the strong model for every event; first attempts follow the strikes.
choose_model() {
  if [ "$1" -ge 2 ]; then echo "$STRONG"; return; fi
  if [ "$EVENT" != stop ]; then echo "$CHEAP"; return; fi
  if [ "$last_outcome" = needs-advice ]; then
    if [ "$last_model" = "$STRONG" ]; then echo BLOCKED; else echo "$STRONG"; fi
    return
  fi
  if [ "$strikes" -ge 3 ]; then echo BLOCKED
  elif [ "$strikes" -ge 2 ]; then echo "$STRONG"
  else echo "$CHEAP"; fi
}

command -v claude >/dev/null 2>&1 || { block "claude is not on PATH; the $EVENT run could not start"; log_run 0 - error; exit 1; }
# version_ge A B: A >= B, dotted numbers
version_ge() {
  local IFS=. i a b
  read -r -a a <<<"$1"; read -r -a b <<<"$2"
  for i in 0 1 2; do
    [ "${a[$i]:-0}" -gt "${b[$i]:-0}" ] 2>/dev/null && return 0
    [ "${a[$i]:-0}" -lt "${b[$i]:-0}" ] 2>/dev/null && return 1
  done
  return 0
}
cv="$(claude --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ -z "$cv" ] || ! version_ge "$cv" "$CLAUDE_MIN_VERSION"; then
  block "claude ${cv:-of unknown version} is older than $CLAUDE_MIN_VERSION, which can keep ambient settings out of a run; update it, then mq answer $PROFILE \"retry\""
  log_run 0 - error; exit 1
fi

# Worktree: a checkout of the base branch the runs work in. Repo-local files come from REPO_DIR.
# Anything short of a git checkout there is BLOCKED: a run in a bare directory would act blind.
WT="${MQ_WORKTREE:-${WORKTREE:-$HOME/.cache/mq/worktrees/$PROFILE}}"
setup_worktree() { # prints what failed
  local base="origin/${BASE_BRANCH:-main}" err
  if [ -n "${REPO_DIR:-}" ]; then
    if [ ! -e "$WT" ]; then
      mkdir -p "$(dirname "$WT")"
      err="$(git -C "$REPO_DIR" fetch -q origin 2>&1)" || { echo "git fetch in $REPO_DIR failed: $err"; return 1; }
      err="$(git -C "$REPO_DIR" worktree add -q --detach "$WT" "$base" 2>&1)" || { echo "git worktree add $WT failed: $err"; return 1; }
    else
      own_checkout || return 1
      err="$(git -C "$WT" fetch -q origin 2>&1)" || { echo "git fetch in $WT failed: $err"; return 1; }
      recover_worktree || return 1
      err="$(git -C "$WT" checkout -q --detach "$base" 2>&1)" || { echo "git checkout $base in $WT failed: $err"; return 1; }
    fi
    local f
    for f in ${COPY_FILES:-}; do
      [ -f "$REPO_DIR/$f" ] && cp -p "$REPO_DIR/$f" "$WT/$f"
    done
  fi
  own_checkout
}
# Its own checkout, not a plain directory that happens to sit inside some other repository.
own_checkout() {
  local top here
  top="$(git -C "$WT" rev-parse --show-toplevel 2>/dev/null)"; here="$(cd "$WT" 2>/dev/null && pwd -P)"
  [ -n "$top" ] && [ "$(cd "$top" && pwd -P)" = "$here" ] || { echo "$WT is not a git checkout"; return 1; }
}
# An earlier run that stopped mid-merge (needs-advice on a conflict, a timeout) leaves an
# unfinished merge, cherry-pick, revert or rebase, or unmerged paths, and every later checkout
# would fail on it. Save what is there under $STATE/interrupted/<time>/ (branch, status, diff.patch
# against HEAD, index.patch for the staged changes, untracked list), abort it, reset the tracked
# files, and say so in state.md and to the person. A staged change whose working file was put back
# to HEAD is in no diff against HEAD, so index.patch is what keeps it.
# Untracked files stay; nothing uses git stash, which the worktree shares with the main checkout.
# Plain uncommitted edits with no such state are left alone. A failed save changes nothing.
recover_worktree() {
  local op ops="" p dir
  for op in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
    p="$(git -C "$WT" rev-parse --git-path "$op" 2>/dev/null)" || continue
    case "$p" in /*) ;; *) p="$WT/$p" ;; esac
    [ -e "$p" ] && ops="$ops $op"
  done
  [ -n "$(git -C "$WT" ls-files -u 2>/dev/null)" ] && ops="$ops unmerged-paths"
  [ -z "$ops" ] && return 0
  ops="${ops# }"
  dir="$STATE/interrupted/$(date -u +%Y%m%dT%H%M%SZ)-$$"
  if ! { mkdir -p "$dir" \
      && { git -C "$WT" symbolic-ref -q --short HEAD || git -C "$WT" rev-parse HEAD; } >"$dir/branch" \
      && git -C "$WT" status --porcelain -b >"$dir/status" \
      && git -C "$WT" diff --binary HEAD >"$dir/diff.patch" \
      && git -C "$WT" diff --cached --binary >"$dir/index.patch" \
      && git -C "$WT" ls-files --others --exclude-standard >"$dir/untracked"; }; then
    echo "$WT has an unfinished operation ($ops) that could not be saved to $dir"; return 1
  fi
  for op in $ops; do
    case "$op" in
      MERGE_HEAD) git -C "$WT" merge --abort ;;
      CHERRY_PICK_HEAD) git -C "$WT" cherry-pick --abort ;;
      REVERT_HEAD) git -C "$WT" revert --abort ;;
      rebase-*) git -C "$WT" rebase --abort ;;
    esac >/dev/null 2>&1
  done
  git -C "$WT" reset -q --hard HEAD 2>/dev/null || { echo "git reset in $WT failed after saving to $dir"; return 1; }
  printf '\n## %s worktree recovered\n\nRECOVERED: %s held an unfinished operation (%s) from an earlier run; its branch, status, diff.patch, index.patch and untracked list are in %s; it was aborted and the tracked files reset.\n' \
    "$(stamp)" "$WT" "$ops" "$dir" >>"$STATE_MD"
  notify_user "Merge queue $PROFILE: the worktree held an unfinished operation ($ops) from an earlier run; saved to $dir, aborted and reset"
}
if ! wt_err="$(setup_worktree)"; then
  block "the $EVENT run could not prepare its worktree: $(tr '\n' ' ' <<<"$wt_err" | cut -c1-300). Options: (a) fix the checkout (REPO_DIR, MQ_WORKTREE), then mq answer $PROFILE \"retry\"; (b) handle the event by hand."
  log_run 0 - error; exit 1
fi

# The allowlist: the adapter's settings plus the profile's build commands ("./gradlew:*" style).
SETTINGS="$STATE/run-settings.json"
jq --arg extra "${BUILD_ALLOW:-}" \
  '.permissions.allow += ($extra | split(" ") | map(select(length > 0)) | map("Bash(" + . + ")"))' \
  "$ADIR/settings.json" >"$SETTINGS"

attempt=1
while :; do
  model=$(choose_model "$attempt")
  if [ "$model" = BLOCKED ]; then
    block "PR ${PR:-?} stopped the queue ${strikes} times (last model: ${last_model:-none}, last outcome: ${last_outcome:-none}). Options: (a) fix it by hand and run mq start $PROFILE <steps>; (b) skip it with mq add/start without it; (c) answer with the decision to take."
    log_run "$attempt" - blocked
    exit 0
  fi
  printf '\n## %s run: event=%s pr=%s model=%s attempt=%s\n\nMESSAGE: %s\n' \
    "$(stamp)" "$EVENT" "${PR:--}" "$model" "$attempt" "$MSG" >>"$STATE_MD"
  mark=$(wc -l <"$STATE_MD")
  notify_user "Merge queue $PROFILE: $MSG"

  PROMPT="$(cat "$RUN/RUNBOOK.md")

---
This run: EVENT=$EVENT PROFILE=$PROFILE MODEL=$model
MESSAGE=$MSG
STATE=$STATE
RUN=$RUN
WORKTREE=$WT
Use \`mq status $PROFILE\` for the queue's verdict. Write your report to $STATE_MD."
  export PROFILE STATE RUN WORKTREE="$WT" MQ_PROFILE="$PROFILE" MQ_STATE="$STATE"
  [ -n "${REPO:-}" ] && export GH_REPO="$REPO"
  export PATH="$RUN/bin:$PATH"
  # --setting-sources "": the user's, the project's and the local settings files stay out, so
  # their hooks and allow rules cannot widen what an unattended run may do.
  ( cd "$WT" && run_with_timeout "${MQ_RUN_TIMEOUT:-1800}" claude -p "$PROMPT" \
      --model "$model" --settings "$SETTINGS" --setting-sources "" --strict-mcp-config \
      --permission-mode dontAsk --no-session-persistence ) >>"$STATE/runs.out" 2>&1
  rc=$?

  section="$(tail -n +"$((mark + 1))" "$STATE_MD")"
  field() { sed -n "s/^$1: *//p" <<<"$section" | head -1; }
  outcome=ok
  # 124 only when the deadline fired (run_with_timeout): a KILL from elsewhere (137) is an error.
  if [ "$rc" -eq 124 ]; then outcome=timeout
  elif [ "$rc" -ne 0 ]; then outcome=error
  elif grep -q '^BLOCKED:' <<<"$section"; then outcome=blocked
  elif grep -q '^STALE:' <<<"$section"; then outcome=stale
  elif ! grep -q '^ready-to-restart:' <<<"$section"; then outcome=no-report
  else
    adv="$(field needs-advice)"; usr="$(field needs-user)"
    if [ -n "$usr" ] && [ "$usr" != none ]; then outcome=blocked
    elif [ -n "$adv" ] && [ "$adv" != none ]; then outcome=needs-advice; fi
  fi
  log_run "$attempt" "$model" "$outcome"

  if [ "$outcome" = needs-advice ] && [ "$model" = "$CHEAP" ] && [ "$attempt" -lt 2 ]; then
    attempt=2; continue   # the stronger model takes the same event
  fi
  case "$outcome" in
    ok|stale) ;;
    blocked) grep -q '^BLOCKED:' <<<"$section" || block "$(field needs-user)" ;;
    needs-advice) block "$model returned needs-advice on $EVENT: $(field needs-advice)" ;;
    timeout) block "the $EVENT run ran past ${MQ_RUN_TIMEOUT:-1800}s and was stopped; nothing was restarted" ;;
    error) block "the $EVENT run failed (exit $rc); see $STATE/runs.out" ;;
    no-report) block "the $EVENT run ($model) exited without a report in state.md; nothing is known to be done. See $STATE/runs.out" ;;
  esac
  break
done
notify_user "Merge queue $PROFILE: run finished ($EVENT, $outcome)"
exit 0
