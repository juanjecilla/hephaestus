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

# Only one run per profile at a time: a second event waits for the first (LOCK_WAIT). The lock
# stays held while this adapter lives or the agent it starts does: the agent's group leader writes
# $STATE/run.agent before the agent starts, and release_lock (this EXIT trap included) keeps both
# while that group lives. So an adapter KILLed past its trap, or one whose run was interrupted
# while the agent went on, leaves a lock the next event waits on until the group is gone
# (mqlib.sh, docs/adr/0002).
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
# The adapter owns only its default worktree; one named by MQ_WORKTREE or WORKTREE may be a
# person's own checkout. Compared by path: a run exports WORKTREE, and a queue it restarts
# passes that on to the next adapter.
DEFAULT_WT="$HOME/.cache/mq/worktrees/$PROFILE"
WT="${MQ_WORKTREE:-${WORKTREE:-$DEFAULT_WT}}"
own_worktree() { [ "$WT" = "$DEFAULT_WT" ]; }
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
      # --no-overwrite-ignore: git otherwise writes over an ignored file at a path $base tracks,
      # with no copy anywhere. Refused, the event is BLOCKED and the file stays.
      err="$(git -C "$WT" checkout -q --no-overwrite-ignore --detach "$base" 2>&1)" || { echo "git checkout $base in $WT failed: $err"; return 1; }
    fi
    # A nested path (cfg/local.properties) needs its directory, which the checkout may lack. A
    # copy that fails is a setup error: a run without the file would build against nothing.
    local f
    for f in ${COPY_FILES:-}; do
      [ -f "$REPO_DIR/$f" ] || continue
      err="$({ mkdir -p "$WT/$(dirname "$f")" && cp -p "$REPO_DIR/$f" "$WT/$f"; } 2>&1)" \
        || { echo "copying COPY_FILES $f from $REPO_DIR into $WT failed: $err"; return 1; }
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
# What an earlier run left in the worktree, before the checkout. An unfinished merge, cherry-pick,
# revert or rebase, or unmerged paths (needs-advice on a conflict, a timeout) would fail every
# later checkout; plain uncommitted edits or new files would ride along onto the next PR's branch.
#   - An unfinished operation, in any worktree: save, abort it, reset the tracked files.
#   - Uncommitted edits and untracked files in the adapter's own worktree: save, reset, clean.
#   - The same in a worktree named by MQ_WORKTREE or WORKTREE: BLOCKED, naming the files, with
#     nothing saved or discarded, since it may be a person's work.
# The save goes to $STATE/interrupted/<time>/: branch, status, diff.patch against HEAD, index.patch
# for the staged changes (a staged change whose working file was put back to HEAD is in no diff
# against HEAD), the untracked list and a copy of each untracked file under untracked-files/, and
# under head-paths/ whatever obstructs a path a restore target tracks that the index or the working
# tree lacks or holds as another type (the list in head-paths.list): a directory or a file at that
# path, or a file at one of its parents. The targets are HEAD and what an abort goes back to: the
# branch tip a rebase started from (rebase-*/orig-head) and the tip a cherry-pick or revert
# sequence started from (sequencer/head). A rebase stopped before the commit that adds h has no h
# at HEAD, but its abort writes the original tip's h over an ignored local one. The abort or the
# reset removes such an obstruction to write the tracked copy, and an ignored one is in no other
# list. Other ignored files (build output) are never written and stay.
# A failed save, an unreadable restore target, or an abort that fails (its stderr goes to
# abort.err), returns before anything is aborted or reset, so the event is BLOCKED with the
# worktree as it was. Nothing uses git stash, which the
# worktree shares with the main checkout. COPY_FILES are the adapter's own copies: never dirt.
recover_worktree() {
  local op ops="" p dir err what f ex=(.)
  for f in ${COPY_FILES:-}; do ex+=(":(exclude)$f"); done
  for op in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
    p="$(git -C "$WT" rev-parse --git-path "$op" 2>/dev/null)" || continue
    case "$p" in /*) ;; *) p="$WT/$p" ;; esac
    [ -e "$p" ] && ops="$ops $op"
  done
  [ -n "$(git -C "$WT" ls-files -u 2>/dev/null)" ] && ops="$ops unmerged-paths"
  ops="${ops# }"
  if [ -z "$ops" ]; then
    wt_clean "${ex[@]}" && return 0
    own_worktree || { not_ours "${ex[@]}"; return 1; }
    what="uncommitted changes"
  else
    what="an unfinished operation ($ops)"
  fi
  dir="$STATE/interrupted/$(date -u +%Y%m%dT%H%M%SZ)-$$"
  restore_targets || { echo "$WT has $what, but what its abort would restore could not be read ($RESTORE_ERR); nothing was aborted or reset"; return 1; }
  save_worktree "$dir" "${ex[@]}" || { echo "$WT has $what that could not be saved to $dir; nothing was reset"; return 1; }
  for op in $ops; do
    case "$op" in
      MERGE_HEAD) err="$(git -C "$WT" merge --abort 2>&1)" ;;
      CHERRY_PICK_HEAD) err="$(git -C "$WT" cherry-pick --abort 2>&1)" ;;
      REVERT_HEAD) err="$(git -C "$WT" revert --abort 2>&1)" ;;
      rebase-*) err="$(git -C "$WT" rebase --abort 2>&1)" ;;
      *) continue ;;
    esac || {
      printf '%s\n' "$err" >"$dir/abort.err"
      echo "aborting $op failed ($(head -2 <<<"$err" | tr '\n' ' ')), so nothing was reset in $WT; saved to $dir (stderr in abort.err)"
      return 1
    }
  done
  err="$(git -C "$WT" reset -q --hard HEAD 2>&1)" || { echo "git reset in $WT failed after saving to $dir: $err"; return 1; }
  if own_worktree; then
    err="$(git -C "$WT" clean -fdq -- "${ex[@]}" 2>&1)" || { echo "git clean in $WT failed after saving to $dir: $err"; return 1; }
  fi
  printf '\n## %s worktree recovered\n\nRECOVERED: %s held %s from an earlier run; saved to %s (branch, status, diff.patch, index.patch, untracked list and untracked-files/, head-paths/), then %s.\n' \
    "$(stamp)" "$WT" "$what" "$dir" "$([ -n "$ops" ] && echo "aborted and the tracked files reset" || echo "reset and cleaned")" >>"$STATE_MD"
  notify_user "Merge queue $PROFILE: the worktree held $what from an earlier run; saved to $dir and reset"
  # Untracked files the reset kept in a worktree that is not ours still ride along: BLOCKED.
  wt_clean "${ex[@]}" || { not_ours "${ex[@]}"; return 1; }
}
# restore_targets: fills RESTORE_TARGETS with HEAD and every tip an abort goes back to. An
# operation directory whose tip cannot be read fails (RESTORE_ERR says which): saving against HEAD
# alone would miss what that abort writes. Not ORIG_HEAD itself: an older reset can leave it stale.
restore_targets() {
  local rel p c
  RESTORE_TARGETS=(HEAD)
  for rel in rebase-merge:orig-head rebase-apply:orig-head sequencer:head; do
    p="$(git -C "$WT" rev-parse --path-format=absolute --git-path "${rel%%:*}" 2>/dev/null)" || { RESTORE_ERR="git rev-parse --git-path failed"; return 1; }
    [ -d "$p" ] || continue
    c="$(cat "$p/${rel#*:}" 2>/dev/null)"
    c="$(git -C "$WT" rev-parse -q --verify "${c:-none}^{commit}" 2>/dev/null)" \
      || { RESTORE_ERR="${rel%%:*}/${rel#*:} names no commit"; return 1; }
    RESTORE_TARGETS+=("$c")
  done
}
# wt_clean PATHSPEC…: no change to a tracked file and no untracked file (ignored ones do not count)
wt_clean() { [ -z "$(git -C "$WT" status --porcelain --untracked-files=all -- "$@" 2>/dev/null)" ]; }
not_ours() {
  echo "$WT has uncommitted changes and is not the adapter's own worktree (MQ_WORKTREE/WORKTREE), so they were left as they are: $(git -C "$WT" status --porcelain --untracked-files=all -- "$@" 2>/dev/null | cut -c4- | head -5 | tr '\n' ' '); commit, move or remove them"
}
# save_worktree DIR PATHSPEC…: one guarded chain; any failure returns 1 before the caller resets.
save_worktree() {
  local dir="$1" f t; shift
  mkdir -p "$dir/untracked-files" \
    && { git -C "$WT" symbolic-ref -q --short HEAD || git -C "$WT" rev-parse HEAD; } >"$dir/branch" \
    && git -C "$WT" status --porcelain -b --untracked-files=all >"$dir/status" \
    && git -C "$WT" diff --binary HEAD >"$dir/diff.patch" \
    && git -C "$WT" diff --cached --binary >"$dir/index.patch" \
    && git -C "$WT" ls-files --others --exclude-standard -- "$@" >"$dir/untracked" \
    && git -C "$WT" ls-files -z --others --exclude-standard -- "$@" >"$dir/untracked.z" \
    && : >"$dir/head-paths.z" \
    || return 1
  # D: a path the target tracks that the index lacks or the working tree deleted; T: another type.
  for t in "${RESTORE_TARGETS[@]:-HEAD}"; do
    git -C "$WT" diff --no-renames --name-only -z --diff-filter=DT "$t" -- "$@" >>"$dir/head-paths.z" || return 1
  done
  while IFS= read -r -d '' f; do
    mkdir -p "$dir/untracked-files/$(dirname "$f")" && cp -pPR "$WT/$f" "$dir/untracked-files/$f" || return 1
  done <"$dir/untracked.z"
  : >"$dir/head-paths.list" || return 1
  while IFS= read -r -d '' f; do
    f="$(obstruction "$f")" || continue
    [ -e "$dir/head-paths/$f" ] || [ -L "$dir/head-paths/$f" ] && continue   # saved already
    printf '%s\n' "$f" >>"$dir/head-paths.list" \
      && mkdir -p "$dir/head-paths/$(dirname "$f")" && cp -pPR "$WT/$f" "$dir/head-paths/$f" || return 1
  done <"$dir/head-paths.z"
  rm -f "$dir/untracked.z" "$dir/head-paths.z"
}
# obstruction PATH: for a path HEAD tracks that is deleted or of another type in the working tree,
# prints what the reset would remove to write it back: a non-directory at one of its parents, or
# whatever sits at PATH itself (a directory, a symlink, a file the index no longer tracks). Fails
# when nothing is in the way.
obstruction() {
  local p="$1" at="" rest="$1" c
  while :; do
    c="${rest%%/*}"; at="${at:+$at/}$c"
    if [ "$at" = "$p" ]; then
      [ -e "$WT/$at" ] || [ -L "$WT/$at" ] || return 1
      printf '%s\n' "$at"; return 0
    fi
    if [ -L "$WT/$at" ] || { [ -e "$WT/$at" ] && [ ! -d "$WT/$at" ]; }; then printf '%s\n' "$at"; return 0; fi
    [ -d "$WT/$at" ] || return 1
    rest="${rest#*/}"
  done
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
  export PROFILE STATE RUN WORKTREE="$WT" MQ_PROFILE="$PROFILE" MQ_STATE="$STATE" \
    EVENT MESSAGE="$MSG" MODEL="$model"
  [ -n "${REPO:-}" ] && export GH_REPO="$REPO"
  export PATH="$RUN/bin:$PATH"
  # --setting-sources "": the user's, the project's and the local settings files stay out, so
  # their hooks and allow rules cannot widen what an unattended run may do.
  # AGENT_RECORD (not exported): the agent's group is recorded against this lock (see above).
  # shellcheck disable=SC2034  # read by run_with_timeout (mqlib.sh) in the subshell below
  AGENT_RECORD="$AGENT_REC"
  ( cd "$WT" && run_with_timeout "${MQ_RUN_TIMEOUT:-1800}" claude -p "$PROMPT" \
      --model "$model" --settings "$SETTINGS" --setting-sources "" --strict-mcp-config \
      --permission-mode dontAsk --no-session-persistence ) >>"$STATE/runs.out" 2>&1
  rc=$?
  # run_with_timeout returns once the agent's group is gone, unless something KILLed the subshell
  # running it: then the group may live on, and _drop_agent_record keeps its record (and with it
  # the lock, past this adapter's exit) until it is gone. Nothing else may start meanwhile.
  if ! _drop_agent_record "$LOCK_TOKEN"; then
    block "the $EVENT run ($model) was interrupted (exit $rc) while its agent kept running; the lock stays held until that agent's process group ($(cut -d' ' -f2 "$AGENT_REC" 2>/dev/null)) exits, and nothing was restarted"
    outcome=error; log_run "$attempt" "$model" "$outcome"
    break
  fi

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
