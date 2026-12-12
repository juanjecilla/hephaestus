#!/bin/bash
# Claude Code adapter: one event-driven run of RUNBOOK.md, headless (see ../README.md).
#   run.sh <profile> <message>      message: a STOP or done line from the queue, `answer`, or `manual`
# Chooses the model from strikes, runs `claude -p` in a worktree under a wall-clock timeout,
# logs one line to runs.log, and writes BLOCKED to state.md when a person has to decide.
# Never bypasses permissions: the allowlist is settings.json plus the profile's BUILD_ALLOW.
set -u
ADIR="$(cd "$(dirname "$0")" && pwd)"
RUN="$(cd "$ADIR/../.." && pwd)"
# shellcheck source=../../bin/mqlib.sh disable=SC1091
. "$RUN/bin/mqlib.sh"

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

log_run() { # attempt model outcome
  printf 'ts=%s event=%s pr=%s model=%s attempt=%s outcome=%s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$EVENT" "$PR" "$2" "$1" "$3" >>"$RUNS"
}
block() { # text: write BLOCKED for a person, tell them, and stop
  printf '\nBLOCKED: %s\n' "$1" >>"$STATE_MD"
  notify_user "Merge queue $PROFILE is blocked: $1"
}

# Strikes: earlier stop events on this PR (first attempts only, so an escalation is one strike).
strikes=0; last_model=""; last_outcome=""
if [ "$EVENT" = stop ] && [ -n "$PR" ]; then
  strikes=$(grep -cE "event=stop pr=$PR model=[^ ]+ attempt=1 " "$RUNS" || true)
  last=$(grep "event=stop pr=$PR " "$RUNS" | tail -1)
  if [ -n "$last" ]; then
    last_model=$(sed -n 's/.* model=\([^ ]*\) .*/\1/p' <<<"$last")
    last_outcome=$(sed -n 's/.* outcome=\([^ ]*\)$/\1/p' <<<"$last")
  fi
fi
CHEAP="${MQ_MODEL_CHEAP:-haiku}"; STRONG="${MQ_MODEL_STRONG:-opus}"

# choose_model ATTEMPT: prints the model, or BLOCKED
choose_model() {
  if [ "$EVENT" != stop ]; then echo "$CHEAP"; return; fi
  if [ "$1" -ge 2 ]; then echo "$STRONG"; return; fi
  if [ "$last_outcome" = needs-advice ]; then
    if [ "$last_model" = "$STRONG" ]; then echo BLOCKED; else echo "$STRONG"; fi
    return
  fi
  if [ "$strikes" -ge 3 ]; then echo BLOCKED
  elif [ "$strikes" -ge 2 ]; then echo "$STRONG"
  else echo "$CHEAP"; fi
}

# Only one run per profile at a time: a second event waits for the first (LOCK_WAIT).
unset MQ_LOCK_OWNER
if ! take_lock; then
  echo "run.sh: the $PROFILE lock is held; $EVENT skipped" >&2
  printf 'ts=%s event=%s pr=%s model=- attempt=0 outcome=skipped-locked\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$EVENT" "$PR" >>"$RUNS"
  exit 75
fi
trap release_lock EXIT
export MQ_LOCK_OWNER=$$

command -v claude >/dev/null 2>&1 || { block "claude is not on PATH; the $EVENT run could not start"; log_run 0 - error; exit 1; }

# Worktree: a checkout of the base branch the runs work in. Repo-local files come from REPO_DIR.
WT="${MQ_WORKTREE:-${WORKTREE:-$HOME/.cache/mq/worktrees/$PROFILE}}"
if [ -n "${REPO_DIR:-}" ]; then
  if [ ! -e "$WT" ]; then
    mkdir -p "$(dirname "$WT")"
    git -C "$REPO_DIR" fetch -q origin >/dev/null 2>&1
    git -C "$REPO_DIR" worktree add -q --detach "$WT" "origin/${BASE_BRANCH:-main}" >/dev/null 2>&1 || true
  else
    git -C "$WT" fetch -q origin >/dev/null 2>&1 && git -C "$WT" checkout -q --detach "origin/${BASE_BRANCH:-main}" >/dev/null 2>&1 || true
  fi
  for f in ${COPY_FILES:-}; do
    [ -f "$REPO_DIR/$f" ] && cp -p "$REPO_DIR/$f" "$WT/$f"
  done
fi
mkdir -p "$WT"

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
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$EVENT" "${PR:--}" "$model" "$attempt" "$MSG" >>"$STATE_MD"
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
  export PATH="$RUN/bin:$PATH"
  ( cd "$WT" && run_with_timeout "${MQ_RUN_TIMEOUT:-1800}" claude -p "$PROMPT" \
      --model "$model" --settings "$SETTINGS" --strict-mcp-config \
      --permission-mode dontAsk --no-session-persistence ) >>"$STATE/runs.out" 2>&1
  rc=$?

  section="$(tail -n +"$((mark + 1))" "$STATE_MD")"
  field() { sed -n "s/^$1: *//p" <<<"$section" | head -1; }
  outcome=ok
  if [ "$rc" -eq 124 ]; then outcome=timeout
  elif [ "$rc" -ne 0 ]; then outcome=error
  elif grep -q '^BLOCKED:' <<<"$section"; then outcome=blocked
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
    ok) ;;
    blocked) grep -q '^BLOCKED:' <<<"$section" || block "$(field needs-user)" ;;
    needs-advice) block "$model returned needs-advice twice on $EVENT: $(field needs-advice)" ;;
    timeout) block "the $EVENT run ran past ${MQ_RUN_TIMEOUT:-1800}s; nothing was restarted" ;;
    error) block "the $EVENT run failed (exit $rc); see $STATE/runs.out" ;;
  esac
  break
done
notify_user "Merge queue $PROFILE: run finished ($EVENT, $outcome)"
exit 0
