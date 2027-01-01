#!/bin/bash
# SC1091: the scripts under test are sourced from a path chosen at run time. SC2016: the fake scripts are written
# in single quotes on purpose, so their $ expand when they run. SC2030/SC2031: SECONDS is the clock the tests move.
# shellcheck disable=SC1091,SC2016,SC2030,SC2031
# Tests for the merge-queue scripts, against a fake `gh` (test/fake-gh) and JSON fixtures.
#   extras/test/queue-test.sh
# shellcheck disable=SC2016  # hooks and fake scripts are single-quoted so the child shell expands them
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; X="$(dirname "$HERE")"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()      { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_file() { if [ -e "$2" ]; then ok "$1"; else bad "$1: no $2"; fi; }
# Both tests: -e follows a symlink, and the lock is a symlink to a token that is no file.
expect_none() { if [ ! -e "$2" ] && [ ! -L "$2" ]; then ok "$1"; else bad "$1: $2 exists"; fi; }

SINCE="2026-11-01T09:00:00Z"
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT
setup() {
  FAKE_DIR="$(mktemp -d)"; export FAKE_DIR; TMPS+=("$FAKE_DIR")
  mkdir "$FAKE_DIR/bin"; ln -s "$HERE/fake-gh" "$FAKE_DIR/bin/gh"
  export PATH="$FAKE_DIR/bin:$PATH" POLL=0 RESOLVE_WAIT=0 SETTLE_WAIT=0 REVIEW_WAIT=2 CHECKS_TIMEOUT=60 RETARGET_WAIT=0 MARGIN=0 RATE_MARGIN=0 MERGEABLE_POLL=0 STAMP="$FAKE_DIR/stamp" QUEUE_TRACKED=1 QUEUE_NOTIFY_CMD='' QUEUE_EXIT_FILE="$FAKE_DIR/last-exit" QUEUE_NO_CAFFEINATE=1
  echo '{"nameWithOwner":"o/r","defaultBranchRef":{"name":"main"}}' >"$FAKE_DIR/repo.json"
}
# pr N STATE [DECISION] [BASE] [COMMENT_BODY]
pr() {
  local comments='[]'; [ -n "${5:-}" ] && comments="[{\"author\":{\"login\":\"coderabbitai\"},\"createdAt\":\"2026-11-01T10:00:00Z\",\"body\":\"$5\"}]"
  local reviews='[]'; [ "$2" != none ] && reviews="[{\"author\":{\"login\":\"coderabbitai\"},\"submittedAt\":\"2026-11-01T10:00:00Z\",\"state\":\"$2\",\"commit\":{\"oid\":\"abc\"}}]"
  cat >"$FAKE_DIR/pr-$1.json" <<J
{"reviews":$reviews,"comments":$comments,"reviewDecision":"${3:-$2}","headRefOid":"abc","baseRefName":"${4:-develop}"}
J
}
checks() { echo "$2" >"$FAKE_DIR/checks-$1${3:+.$3}.json"; }
# wait_for FILE TEXT: up to ~10 s
wait_for() { local _; for _ in $(seq 1 100); do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
REQ_PASS='[{"name":"build","bucket":"pass","required":true}]'
DEPENDABOT_QUEUED='{"name":".github/dependabot.yml","bucket":"pending","required":false}'

echo "fullreview.sh"
setup; pr 1 APPROVED; checks 1 "[{\"name\":\"build\",\"bucket\":\"pass\",\"required\":true},$DEPENDABOT_QUEUED]"
out="$(cd / && "$X/fullreview.sh" 1 "$SINCE")"
expect_has "an approved PR merges although a check nothing requires never leaves the queue" "$out" "merged 1"
expect_file "and the merge was asked for" "$FAKE_DIR/merged-1"
expect_has "it asks gh for the required checks only" "$(cat "$FAKE_DIR/log")" "pr checks 1 --repo o/r --required"
expect_none "and never watches the queued one" "$FAKE_DIR/stalled"

setup; pr 2 APPROVED; checks 2 '[{"name":"build","bucket":"fail","required":true}]'
out="$("$X/fullreview.sh" 2 "$SINCE")"
expect "a failing required check stops the queue" "$out" "review 2: APPROVED
STOP 2: CI failing"
expect_none "and nothing merges" "$FAKE_DIR/merged-2"

setup; pr 3 APPROVED; checks 3 '[{"name":"build","bucket":"pending","required":true}]'
out="$(CHECKS_TIMEOUT=0 "$X/fullreview.sh" 3 "$SINCE")"
expect_has "a required check that never finishes stops with a reason instead of hanging" "$out" "STOP 3: required checks still pending"
expect_none "and nothing merges" "$FAKE_DIR/merged-3"

setup; pr 4 APPROVED; checks 4 '[{"name":"build","bucket":"pending","required":true}]' 1; checks 4 "$REQ_PASS" 2
out="$("$X/fullreview.sh" 4 "$SINCE")"
expect_has "a required check that finishes while waiting is waited for" "$out" "merged 4"

setup; pr 5 CHANGES_REQUESTED; checks 5 "$REQ_PASS"
out="$("$X/fullreview.sh" 5 "$SINCE")"
expect_has "changes requested stops" "$out" "STOP 5: review state=CHANGES_REQUESTED"
expect_none "and nothing merges" "$FAKE_DIR/merged-5"

setup; pr 6 none APPROVED develop "Review limit reached"; checks 6 "$REQ_PASS"
# The head was approved before the limit reply: the review list carries that approval, older than SINCE.
jq '.reviews = [{"author":{"login":"coderabbitai"},"submittedAt":"2026-11-01T08:00:00Z","state":"APPROVED","commit":{"oid":"abc"}}]' "$FAKE_DIR/pr-6.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-6.json"
out="$("$X/fullreview.sh" 6 "$SINCE")"
expect_has "a rate-limit reply after the head was approved still merges" "$out" "merged 6"

setup; pr 7 none CHANGES_REQUESTED develop "Review limit reached"; checks 7 "$REQ_PASS"
out="$("$X/fullreview.sh" 7 "$SINCE")"
expect "a rate limit with no approval of the head stops" "$out" "STOP 7: rate limited (full review)"

# limited N WAIT_TEXT: a rate-limit reply posted after the request (2099), no review yet
limited() { pr "$1" none CHANGES_REQUESTED develop "Review limit reached. Your next included review will be available in $2."
  jq '.comments[0].createdAt = "2099-01-01T00:00:00Z"' "$FAKE_DIR/pr-$1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-$1.json"; }
approved_later() { echo "{\"reviews\":[{\"author\":{\"login\":\"coderabbitai\"},\"submittedAt\":\"2099-01-01T00:00:00Z\",\"state\":\"APPROVED\",\"commit\":{\"oid\":\"abc\"}}],\"comments\":[],\"reviewDecision\":\"APPROVED\",\"headRefOid\":\"abc\",\"baseRefName\":\"develop\"}" >"$FAKE_DIR/on-comment-$1.json"; }

setup; limited 40 "0 seconds"; approved_later 40; checks 40 "$REQ_PASS"
out="$(RATE_MARGIN=0 "$X/fullreview.sh" 40 "$SINCE")"
expect_has "a rate limit with seconds to go is sat out and asked again" "$out" "merged 40"
expect_has "with a new request" "$(cat "$FAKE_DIR/log")" "pr comment 40 --repo o/r --body @coderabbitai full review"
expect_has "which is recorded for the next window" "$(cat "$FAKE_DIR/stamp" 2>/dev/null)" "$(date +%s | cut -c1-6)"

setup; limited 41 "47 minutes"; checks 41 "$REQ_PASS"
out="$("$X/fullreview.sh" 41 "$SINCE")"
expect "a long stated wait still stops at once" "$out" "STOP 41: rate limited (full review)"
expect "without asking again" "$(grep -c 'pr comment 41' "$FAKE_DIR/log")" "0"

setup; limited 42 "1 minute and 5 seconds"; checks 42 "$REQ_PASS"
out="$(RATE_RETRY_MAX=64 "$X/fullreview.sh" 42 "$SINCE")"
expect "minutes and seconds both count towards the stated wait (65 s is over a 64 s limit)" "$out" "STOP 42: rate limited (full review)"
expect "so it does not ask again" "$(grep -c 'pr comment 42' "$FAKE_DIR/log")" "0"

setup; pr 8 none; checks 8 "$REQ_PASS"
out="$(REVIEW_WAIT=1 "$X/fullreview.sh" 8 "$SINCE")"
expect "no review at all stops after REVIEW_WAIT polls" "$out" "STOP 8: no full review in 1 polls"

setup; pr 9 APPROVED; checks 9 "$REQ_PASS"; touch "$FAKE_DIR/fail-merge"
out="$("$X/fullreview.sh" 9 "$SINCE")"
expect_has "a refused merge stops" "$out" "STOP 9: merge refused"

# comments N ROOT_IDS [REPLIED_IDS]: CodeRabbit root comments on PR N, and a person's reply to some
comments() {
  local roots="$2" replied="${3:-}" id out='[]'
  mkdir -p "$FAKE_DIR/api"
  for id in $roots; do out="$(jq --argjson i "$id" '. + [{"id":$i,"in_reply_to_id":null,"user":{"login":"coderabbitai[bot]"}}]' <<<"$out")"; done
  for id in $replied; do out="$(jq --argjson i "$id" '. + [{"id":($i+1000),"in_reply_to_id":$i,"user":{"login":"someone"}}]' <<<"$out")"; done
  echo "$out" >"$FAKE_DIR/api/repos_o_r_pulls_$1_comments.json"
}
echo "unanswered.sh"
setup; comments 50 "1 2 3" "2"
expect "it counts the root comments nobody answered" "$(REPO=o/r "$X/unanswered.sh" 50)" "2"
setup
expect "no comments at all is a real 0" "$(REPO=o/r "$X/unanswered.sh" 51)" "0"
setup; comments 53 "7"; mv "$FAKE_DIR/api/repos_o_r_pulls_53_comments.json" "$FAKE_DIR/api/repos_o_r_pulls_53_comments.p2.json"
comments 53 "1 2"
expect "it counts the comments on every page, not the first 30 only" "$(REPO=o/r "$X/unanswered.sh" 53)" "3"
setup; comments 52 "1"; touch "$FAKE_DIR/fail-api"
out="$(REPO=o/r "$X/unanswered.sh" 52 2>/dev/null)"; rc=$?
expect "a failed comments request is an error, not 0" "$rc:$out" "1:"

echo "fullreview.sh: its own resolve after Full review finished"
# finished N: no new review, but CodeRabbit's "Full review finished" after SINCE; decision CHANGES_REQUESTED
finished() { pr "$1" none CHANGES_REQUESTED develop "Full review finished"
  echo '{"reviews":[],"comments":[],"reviewDecision":"APPROVED","headRefOid":"abc","baseRefName":"develop"}' >"$FAKE_DIR/on-comment-$1.json"; }
setup; finished 60; comments 60 "1 2" "2"; checks 60 "$REQ_PASS"
out="$("$X/fullreview.sh" 60 "$SINCE")"
expect "an unanswered finding stops before the resolve" "$out" "STOP 60: review state=CHANGES_REQUESTED inline=1 unanswered"
expect "no resolve is asked for" "$(grep -c 'resolve' "$FAKE_DIR/log")" "0"
expect_none "and nothing merges" "$FAKE_DIR/merged-60"
setup; finished 61; comments 61 "1"; checks 61 "$REQ_PASS"; touch "$FAKE_DIR/fail-api"
out="$("$X/fullreview.sh" 61 "$SINCE" 2>/dev/null)"
expect "a comments request that fails stops too, instead of counting 0" "$out" "STOP 61: could not count unanswered review comments"
expect "with no resolve" "$(grep -c 'resolve' "$FAKE_DIR/log")" "0"
expect_none "and no merge" "$FAKE_DIR/merged-61"
setup; finished 62; comments 62 "1 2" "1 2"; checks 62 "$REQ_PASS"
out="$("$X/fullreview.sh" 62 "$SINCE")"
expect "every finding answered: it resolves" "$(grep -c 'pr comment 62 --repo o/r --body @coderabbitai resolve' "$FAKE_DIR/log")" "1"
expect_has "and merges on the approval that brings" "$out" "merged 62"

echo "fullqueue.sh"
setup; pr 10 APPROVED develop
out="$(cd / && BASE_BRANCH=develop "$X/fullqueue.sh" base:10)"
expect "a PR GitHub already retargeted is left alone" "$out" "already on develop: 10
all done"
expect "with no edit" "$(grep -c 'pr edit' "$FAKE_DIR/log")" "0"

setup; pr 11 APPROVED APPROVED feat/x
out="$(BASE_BRANCH=develop "$X/fullqueue.sh" base:11)"
expect_has "a stacked PR is retargeted" "$out" "retargeted 11"
expect_has "onto the configured base" "$(cat "$FAKE_DIR/log")" "pr edit 11 --repo o/r --base develop"

setup; pr 30 APPROVED APPROVED feat/x; echo develop >"$FAKE_DIR/race-edit-30"
out="$(BASE_BRANCH=develop "$X/fullqueue.sh" base:30 2>&1)"
expect "a retarget that loses the race to GitHub's own carries on" "$out" "already on develop: 30 (GitHub retargeted it)
all done"

setup; pr 31 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
out="$(BASE_BRANCH=develop "$X/fullqueue.sh" base:31 2>&1)"
expect "a retarget that fails with the base unchanged stops" "$out" "STOP 31: could not retarget onto develop
REMAINING: base:31"

setup; pr 12 APPROVED
out="$("$X/fullqueue.sh" close:12:13)"
expect_has "close:N:M closes N" "$out" "closed 12"
expect_has "naming its replacement" "$(cat "$FAKE_DIR/log")" "pr close 12 --repo o/r --comment Superseded by #13."

setup; pr 14 none; checks 14 "$REQ_PASS"; pr 15 APPROVED feat/y
out="$(WINDOW=0 REVIEW_WAIT=1 BASE_BRANCH=develop "$X/fullqueue.sh" 14 base:15)"
expect_has "a stop prints the steps left, the stopped PR first" "$out" "REMAINING: 14 base:15"
expect "and runs none of them" "$(grep -c 'pr edit 15' "$FAKE_DIR/log")" "0"

setup; pr 50 APPROVED CHANGES_REQUESTED; checks 50 "$REQ_PASS"
out="$(REVIEW_WAIT=1 "$X/fullreview.sh" 50 2000-01-01T00:00:00Z)"
expect_has "an approval replaced by a later review stops before merging" "$out" "STOP 50: review state=CHANGES_REQUESTED (a later review replaced the approval)"
expect "and nothing is merged" "$([ -e "$FAKE_DIR/merged-50" ] && echo yes || echo no)" "no"

echo "every gh call goes to the profile's repository"
setup; pr 80 APPROVED; checks 80 "$REQ_PASS"
out="$(cd / && GH_REPO=other/elsewhere REPO=o/r "$X/fullreview.sh" 80 "$SINCE")"
expect_has "fullreview.sh merges" "$out" "merged 80"
expect "and names the repository on every pr call, whatever the caller's GH_REPO" \
  "$(grep '^pr ' "$FAKE_DIR/log" | grep -vc -- '--repo o/r')" "0"

setup; pr 81 APPROVED develop
GH_REPO=other/elsewhere REPO=o/r BASE_BRANCH=develop "$X/fullqueue.sh" base:81 >/dev/null 2>&1
expect "the queue exports the profile's repository as GH_REPO to every gh it runs" \
  "$(sort -u "$FAKE_DIR/gh-repo-env" | tr '\n' ' ')" "o/r "

echo "fullqueue.sh close"
setup; pr 82 APPROVED; touch "$FAKE_DIR/fail-close"
out="$("$X/fullqueue.sh" close:82:83 2>&1)"
expect_has "a close that fails stops with a STOP line" "$out" "STOP 82: could not close"
expect_has "which the exit record names, so the stop reaches the adapter as a stop" "$(cat "$FAKE_DIR/last-exit")" "stop=STOP 82: could not close"

setup; pr 84 APPROVED; jq '.state = "CLOSED"' "$FAKE_DIR/pr-84.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-84.json"
out="$("$X/fullqueue.sh" close:84:85 2>&1)"
expect_has "a PR already closed counts as closed" "$out" "closed 84"
expect "without closing it again" "$(grep -c 'pr close 84' "$FAKE_DIR/log")" "0"

echo "fullqueue.sh exit record"
setup; pr 60 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
BASE_BRANCH=develop "$X/fullqueue.sh" base:60 >/dev/null 2>&1
rec="$(cat "$FAKE_DIR/last-exit" 2>/dev/null)"
expect_has "a stop leaves a record saying it stopped" "$rec" "status=stopped"
expect_has "naming the STOP line" "$rec" "stop=STOP 60: could not retarget onto develop"
expect_has "and the steps left" "$rec" "remaining=base:60"

setup; pr 61 APPROVED develop
BASE_BRANCH=develop "$X/fullqueue.sh" base:61 >/dev/null 2>&1
rec="$(cat "$FAKE_DIR/last-exit" 2>/dev/null)"
expect_has "a queue that ran every step records that it is done" "$rec" "status=done"
expect_has "with nothing left" "$rec" "remaining="

setup; pr 62 none; checks 62 "$REQ_PASS"
WINDOW=0 REVIEW_WAIT=1 BASE_BRANCH=develop "$X/fullqueue.sh" 62 >/dev/null 2>&1
expect_has "a stop raised inside chain.sh is named too, not only fullqueue.sh's own" "$(cat "$FAKE_DIR/last-exit" 2>/dev/null)" "stop=STOP 62:"

# A worker KILLed before its STOP line: the queue names the PR it was on, so the stop still
# reaches the adapter as a stop on that PR (a record with no stop reads as a manual event).
setup; fq="$(mktemp -d)"; TMPS+=("$fq"); cp "$X"/*.sh "$fq/"
printf '#!/bin/bash\n[ "$1" = 90 ] && { echo "merged 90"; exit 0; }\necho "working on $1"; kill -KILL $$\n' >"$fq/chain.sh"
QUEUE_NOTIFY_CMD='printf %s "$1" >"$FAKE_DIR/notified"' "$fq/fullqueue.sh" 90 91 92 >"$FAKE_DIR/out" 2>&1; rc=$?
rec="$(cat "$FAKE_DIR/last-exit" 2>/dev/null)"
expect "a worker that dies without a STOP still stops the queue" "$rc" "1"
expect_has "and the record names a fallback STOP for the PR it was on" "$rec" "stop=STOP 91: worker died without a stop line"
expect_has "with the steps left, that PR first" "$rec" "remaining=91 92"
expect "and the notification is that STOP plus the steps left, as the adapter expects" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "STOP 91: worker died without a stop line (left: 91 92)"
printf '#!/bin/bash\necho "STOP $1: review state=CHANGES_REQUESTED"; kill -KILL $$\n' >"$fq/chain.sh"
"$fq/fullqueue.sh" 93 >"$FAKE_DIR/out" 2>&1
expect_has "a worker that printed its STOP before dying keeps that STOP" "$(cat "$FAKE_DIR/last-exit" 2>/dev/null)" "stop=STOP 93: review state=CHANGES_REQUESTED"
expect "and gets no fallback line" "$(grep -c 'worker died' "$FAKE_DIR/out")" "0"

# A step that dies while its `gh pr merge` runs: the orphaned merge stays in the queue's group
# (mq starts the queue as a group leader, as here), and no stop is recorded or notified before it
# is gone (docs/adr/0002 "Stopping a failed step"). A restart must not replay a merge still running.
fq_leader() { # QUEUE_NOTIFY_CMD-style hook appends to order; runs fullqueue.sh STEP as a group leader
  set -m; QUEUE_NOTIFY_CMD='echo notified >>"$FAKE_DIR/order"' REPO=o/r "$fq/fullqueue.sh" "$1" >"$FAKE_DIR/out" 2>&1 & q=$!; set +m
  wait "$q"
}
setup; fq="$(mktemp -d)"; TMPS+=("$fq"); cp "$X"/*.sh "$fq/"
printf '#!/bin/bash
gh pr merge "$1" --squash >/dev/null 2>&1 &
sleep 0.5; echo "working on $1"; kill -KILL $$
' >"$fq/chain.sh"
echo 2 >"$FAKE_DIR/merge-delay"
fq_leader 94; rc=$?
expect "a step that dies mid-merge stops the queue" "$rc" "1"
expect "the stop is notified only after the orphaned merge finished" "$(tr '\n' ' ' <"$FAKE_DIR/order" 2>/dev/null)" "merged notified "
expect_has "and the record is the usual stop" "$(cat "$FAKE_DIR/last-exit")" "stop=STOP 94: worker died without a stop line"
setup; echo 30 >"$FAKE_DIR/merge-delay"
QUEUE_STEP_EXIT_WAIT=1 QUEUE_STEP_STOP_WAIT=1 fq_leader 95
expect "a merge that outlives the wait is stopped first: no merge, then the notification" "$(tr '\n' ' ' <"$FAKE_DIR/order" 2>/dev/null)" "notified "
expect "and it is gone by then" "$(kill -0 "$(cat "$FAKE_DIR/merge-pid")" 2>/dev/null && echo alive || echo gone)" "gone"
# One that will not stop (faked: kill is a no-op for the fullqueue.sh copy): no record, no notify.
setup; echo 20 >"$FAKE_DIR/merge-delay"; sed -i.bak -e 's/do kill -TERM /do : /' -e 's/do kill -KILL /do : /' "$fq/fullqueue.sh"
printf '#!/bin/bash
gh pr merge "$1" --squash >/dev/null 2>&1 &
sleep 0.5; kill -KILL $$
' >"$fq/chain.sh"
QUEUE_STEP_EXIT_WAIT=0 QUEUE_STEP_STOP_WAIT=0 fq_leader 96; rc=$?
expect "a step whose processes will not stop fails the queue" "$rc" "1"
expect_has "and the record stays running, for the watchdog's DIED" "$(cat "$FAKE_DIR/last-exit")" "status=running"
expect_has "and it says why" "$(cat "$FAKE_DIR/out")" "did not stop"
expect "with no stop notified" "$(cat "$FAKE_DIR/order" 2>/dev/null | grep -c notified)" "0"
kill "$(cat "$FAKE_DIR/merge-pid")" 2>/dev/null; cp "$X/fullqueue.sh" "$fq/fullqueue.sh"

# The record is what mq start, status.sh and the adapter read: one that cannot be written stops the
# queue before any gh call, and a final one that fails sends no normal notification.
setup; pr 66 APPROVED develop
QUEUE_EXIT_FILE="$FAKE_DIR/missing/last-exit" QUEUE_NOTIFY_CMD='printf %s "$1" >"$FAKE_DIR/notified"' \
  BASE_BRANCH=develop "$X/fullqueue.sh" base:66 >"$FAKE_DIR/out" 2>&1; rc=$?
expect "a running record that cannot be written stops the queue" "$rc" "1"
expect "before any gh call" "$(cat "$FAKE_DIR/log" 2>/dev/null | wc -l | tr -d ' ')" "0"
expect_has "and says why" "$(cat "$FAKE_DIR/out")" "cannot be written"
expect_none "with no notification" "$FAKE_DIR/notified"
setup; fq="$(mktemp -d)"; TMPS+=("$fq"); cp "$X"/*.sh "$fq/"; mkdir "$FAKE_DIR/rec"
printf '#!/bin/bash
rm -rf "$(dirname "$QUEUE_EXIT_FILE")"; echo "merged $1"
' >"$fq/chain.sh"
QUEUE_EXIT_FILE="$FAKE_DIR/rec/last-exit" QUEUE_NOTIFY_CMD='printf %s "$1" >"$FAKE_DIR/notified"' \
  REPO=o/r BASE_BRANCH=develop "$fq/fullqueue.sh" 67 >"$FAKE_DIR/out" 2>&1; rc=$?
expect "a final record that cannot be written fails the queue" "$rc" "1"
expect_has "and says so" "$(cat "$FAKE_DIR/out")" "could not be written (status=done"
expect_none "instead of a normal notification" "$FAKE_DIR/notified"
setup; mkdir "$FAKE_DIR/rec"
printf '#!/bin/bash\nchmod 555 "$(dirname "$QUEUE_EXIT_FILE")"; echo "merged $1"\n' >"$fq/chain.sh"
QUEUE_EXIT_FILE="$FAKE_DIR/rec/last-exit" QUEUE_NOTIFY_CMD='printf %s "$1" >"$FAKE_DIR/notified"' \
  REPO=o/r BASE_BRANCH=develop "$fq/fullqueue.sh" 68 >"$FAKE_DIR/out" 2>&1; rc=$?
chmod 755 "$FAKE_DIR/rec"
expect "a final record refused by a read-only directory fails the queue too" "$rc $(cat "$FAKE_DIR/notified" 2>/dev/null)" "1 "
expect_has "and leaves the running record whole, for the watchdog's DIED" "$(cat "$FAKE_DIR/rec/last-exit" 2>/dev/null)" "status=running"

setup; pr 63 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
QUEUE_NOTIFY_CMD='printf %s "$1" >"$FAKE_DIR/notified"' BASE_BRANCH=develop "$X/fullqueue.sh" base:63 >/dev/null 2>&1
expect_has "a stop runs the notify hook with the STOP line" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "STOP 63: could not retarget onto develop"

setup; pr 64 APPROVED develop
QUEUE_NOTIFY_CMD='printf %s "$1" >"$FAKE_DIR/notified"' BASE_BRANCH=develop "$X/fullqueue.sh" base:64 >/dev/null 2>&1
expect_has "a finished queue runs it too" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "all done"

setup; pr 65 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
QUEUE_NOTIFY_CMD='exit 7' BASE_BRANCH=develop "$X/fullqueue.sh" base:65 >/dev/null 2>&1; rc=$?
expect "a notify hook that fails does not change the queue's exit code" "$rc" "1"
expect_has "nor lose the record" "$(cat "$FAKE_DIR/last-exit" 2>/dev/null)" "status=stopped"

setup; pr 66 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >"$FAKE_DIR/osascript-args"\n' >"$FAKE_DIR/bin/osascript"; chmod +x "$FAKE_DIR/bin/osascript"
env -u QUEUE_NOTIFY_CMD BASE_BRANCH=develop "$X/fullqueue.sh" base:66 >/dev/null 2>&1
expect_has "with no hook set, a stop raises a macOS notification when osascript exists" "$(cat "$FAKE_DIR/osascript-args" 2>/dev/null)" "STOP 66: could not retarget onto develop"

setup; pr 67 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
printf '#!/bin/bash\necho called >"$FAKE_DIR/osascript-args"\n' >"$FAKE_DIR/bin/osascript"; chmod +x "$FAKE_DIR/bin/osascript"
BASE_BRANCH=develop "$X/fullqueue.sh" base:67 >/dev/null 2>&1
expect_none "an empty QUEUE_NOTIFY_CMD switches notifications off" "$FAKE_DIR/osascript-args"

setup; pr 68 APPROVED APPROVED feat/x
out="$(env -u QUEUE_TRACKED BASE_BRANCH=develop "$X/fullqueue.sh" base:68 2>&1)"; rc=$?
expect "a queue not started as a tracked background task refuses (a nohup start hid a STOP for hours)" "$rc" "2"
expect_has "and says how to start it" "$out" "run_in_background"
expect "and runs no step" "$(cat "$FAKE_DIR/log" 2>/dev/null | grep -c 'pr edit')" "0"

setup; pr 69 APPROVED develop
out="$(env -u QUEUE_TRACKED QUEUE_DETACHED_OK=1 BASE_BRANCH=develop "$X/fullqueue.sh" base:69 2>&1)"
expect_has "QUEUE_DETACHED_OK=1 lets a deliberate detached start through" "$out" "all done"

setup; pr 72 APPROVED develop
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >"$FAKE_DIR/caffeinate-args"\n' >"$FAKE_DIR/bin/caffeinate"; chmod +x "$FAKE_DIR/bin/caffeinate"
QUEUE_NO_CAFFEINATE='' BASE_BRANCH=develop "$X/fullqueue.sh" base:72 >/dev/null 2>&1
wait_for "$FAKE_DIR/caffeinate-args" "-w"   # a background child: poll, a fixed pause flaked under load
args="$(cat "$FAKE_DIR/caffeinate-args" 2>/dev/null)"
expect_has "the queue asks caffeinate to keep the Mac awake (idle sleep stalls its waits)" "$args" "-i"
expect_has "for as long as the queue's own process lives" "$args" "-w"

setup; pr 73 APPROVED develop
printf '#!/bin/bash\necho called >"$FAKE_DIR/caffeinate-args"\n' >"$FAKE_DIR/bin/caffeinate"; chmod +x "$FAKE_DIR/bin/caffeinate"
QUEUE_NO_CAFFEINATE=1 BASE_BRANCH=develop "$X/fullqueue.sh" base:73 >/dev/null 2>&1; sleep 0.3
expect_none "QUEUE_NO_CAFFEINATE=1 opts out" "$FAKE_DIR/caffeinate-args"

echo "status.sh"
setup; pr 70 APPROVED develop
BASE_BRANCH=develop "$X/fullqueue.sh" base:70 >/dev/null 2>&1
expect_has "a finished queue's record reads DONE" "$("$X/status.sh" "$FAKE_DIR/last-exit")" "DONE"

setup; printf 'status=stopped\nat=2026-11-20T00:28:25Z\nstop=STOP 1005: merge conflict with base\nremaining=1005 935\n' >"$FAKE_DIR/last-exit"
out="$("$X/status.sh" "$FAKE_DIR/last-exit")"; rc=$?
expect_has "a stopped queue shows the STOP line" "$out" "STOP 1005: merge conflict with base"
expect_has "and what is left" "$out" "1005 935"
expect "and exits non-zero so a poll notices" "$rc" "1"

setup; printf 'status=running\npid=%s\nat=2026-11-20T00:28:25Z\n' "$$" >"$FAKE_DIR/last-exit"
expect_has "a live pid reads RUNNING" "$("$X/status.sh" "$FAKE_DIR/last-exit")" "RUNNING"

setup; printf 'status=running\npid=999999\nat=2026-11-20T00:28:25Z\n' >"$FAKE_DIR/last-exit"
out="$("$X/status.sh" "$FAKE_DIR/last-exit")"; rc=$?
expect_has "a running record whose process is gone reads DIED (killed, or crashed before it could record)" "$out" "DIED"
expect "non-zero too" "$rc" "1"

setup; pr 71 APPROVED APPROVED feat/x; touch "$FAKE_DIR/fail-edit"
RETARGET_WAIT=2 BASE_BRANCH=develop "$X/fullqueue.sh" base:71 >/dev/null 2>&1 & qpid=$!
sleep 1
rec="$(cat "$FAKE_DIR/last-exit" 2>/dev/null)"
expect_has "a queue records itself as running as soon as it starts" "$rec" "status=running"
expect_has "with its pid, so status.sh can tell a live queue from a dead one" "$rec" "pid=$qpid"
wait $qpid
expect_has "and the stop replaces it when the queue ends" "$(cat "$FAKE_DIR/last-exit")" "status=stopped"

echo "nextpr.sh"
# fresh N: a PR whose review lands after nextpr.sh asks for it
fresh() { jq '.reviews[0].submittedAt = "2099-01-01T00:00:00Z"' "$FAKE_DIR/pr-$1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-$1.json"; }
setup; pr 32 APPROVED; fresh 32; checks 32 "$REQ_PASS"; echo 0 >"$FAKE_DIR/stamp"
out="$("$X/nextpr.sh" 32 3600)"
expect_has "a window that ran out long ago is not slept again" "$out" "merged 32"
log="$(cat "$FAKE_DIR/log")"
expect "the branch is brought up to date while still a draft, before it is marked ready" \
  "$(grep -nE 'pr (update-branch|ready) 32' <<<"$log" | head -2 | sed 's/:.*pr / /' | cut -d' ' -f2 | tr '\n' ' ')" "update-branch update-branch "
expect_has "the review request is recorded" "$(cat "$FAKE_DIR/stamp")" "$(date +%s | cut -c1-6)"

setup; pr 35 APPROVED; fresh 35; checks 35 '[{"name":"build","bucket":"fail","required":true}]'; echo 0 >"$FAKE_DIR/stamp"
out="$("$X/nextpr.sh" 35 3600)"
expect "a PR already red stops before its review is asked for" "$out" "STOP 35: CI failing before review (no review spent)"
expect "so no review is spent" "$(grep -c 'pr comment 35' "$FAKE_DIR/log")" "0"
expect "and it stays a draft" "$(grep -c 'pr ready 35' "$FAKE_DIR/log")" "0"

conflicting() { jq ".mergeable = \"$2\"" "$FAKE_DIR/pr-$1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-$1.json"; }
setup; pr 36 APPROVED; fresh 36; checks 36 "$REQ_PASS"; conflicting 36 CONFLICTING; echo 0 >"$FAKE_DIR/stamp"
out="$("$X/nextpr.sh" 36 3600)"
expect "a PR that conflicts with its base stops before its review is asked for" "$out" "STOP 36: merge conflict with base (no review spent)"
expect "so no review is spent on it" "$(grep -c 'pr comment 36' "$FAKE_DIR/log")" "0"

setup; pr 37 APPROVED; fresh 37; checks 37 "$REQ_PASS"; conflicting 37 MERGEABLE; echo 0 >"$FAKE_DIR/stamp"
expect_has "a mergeable PR goes on to its review" "$("$X/nextpr.sh" 37 3600)" "merged 37"

setup; pr 38 APPROVED; checks 38 "$REQ_PASS"; conflicting 38 CONFLICTING; touch "$FAKE_DIR/fail-merge"
out="$(REVIEW_WAIT=1 "$X/fullreview.sh" 38 2000-01-01T00:00:00Z)"
expect_has "a merge refused over a conflict says so" "$out" "STOP 38: merge conflict with base"

setup; pr 33 APPROVED; fresh 33; checks 33 "$REQ_PASS"; date +%s >"$FAKE_DIR/stamp"
start=$SECONDS; "$X/nextpr.sh" 33 2 >/dev/null
expect "a review asked for just now waits out the rest of the window" "$(( SECONDS - start >= 1 ))" "1"

setup; pr 34 APPROVED; fresh 34; checks 34 "$REQ_PASS"; rm -f "$FAKE_DIR/stamp"
start=$SECONDS; "$X/nextpr.sh" 34 2 >/dev/null
expect "with no record of a request it waits the whole window" "$(( SECONDS - start >= 2 ))" "1"

setup; pr 39 APPROVED; jq '.state = "MERGED"' "$FAKE_DIR/pr-39.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-39.json"
out="$("$X/nextpr.sh" 39 3600)"
expect "a PR that already merged (a queue stopped mid-merge) is reported merged" "$out" "merged 39"
expect "and nothing is done to it: no update, no review request" "$(grep -cE 'pr (update-branch|ready|comment) 39' "$FAKE_DIR/log")" "0"

echo "GitHub unreachable"
setup; pr 80 APPROVED; fresh 80; checks 80 "$REQ_PASS"; echo 0 >"$FAKE_DIR/stamp"; touch "$FAKE_DIR/fail-comment"
out="$("$X/nextpr.sh" 80 3600)"; rc=$?
expect_has "a review request that GitHub refuses stops at once, naming it (a dropped network once read as 'no review')" "$out" "STOP 80: could not ask for the review"
expect "with a non-zero exit" "$rc" "1"
expect "and no request is recorded, so the window is not burned" "$(cat "$FAKE_DIR/stamp")" "0"

setup; pr 81 APPROVED; fresh 81; checks 81 "$REQ_PASS"; echo 0 >"$FAKE_DIR/stamp"; touch "$FAKE_DIR/fail-ready"
out="$("$X/nextpr.sh" 81 3600)"
expect_has "a PR that cannot be marked ready stops before any request" "$out" "STOP 81: could not mark it ready"
expect "so nothing is asked of CodeRabbit" "$(grep -c 'pr comment 81' "$FAKE_DIR/log")" "0"

setup; pr 82 none; touch "$FAKE_DIR/fail-view"
out="$(NET_FAIL_MAX=3 REVIEW_WAIT=2 "$X/fullreview.sh" 82 2000-01-01T00:00:00Z)"
expect_has "a poll loop that cannot reach GitHub says so instead of 'no review'" "$out" "STOP 82: GitHub unreachable"

setup; pr 83 APPROVED; checks 83 "$REQ_PASS"; echo 3 >"$FAKE_DIR/flaky-view-83"
out="$(NET_FAIL_MAX=10 REVIEW_WAIT=2 "$X/fullreview.sh" 83 2000-01-01T00:00:00Z)"
expect_has "a short network drop does not use up the review polls" "$out" "merged 83"

setup; pr 84 none
out="$(REVIEW_WAIT=2 "$X/fullreview.sh" 84 2000-01-01T00:00:00Z)"
expect_has "no review with GitHub reachable still reads as no review" "$out" "STOP 84: no full review in 2 polls"


echo "chain.sh"
setup; lone="$(mktemp -d)"; TMPS+=("$lone"); cp "$X/chain.sh" "$lone/"
out="$("$lone/chain.sh" 16)"
expect_has "a missing nextpr.sh stops with where it looked (a /tmp cleaner deleted it once)" "$out" "STOP 16: nextpr.sh missing in $lone"

echo "queue.sh"
Q="$X/../queue.sh"
# qpr N DECISION: a PR whose CodeRabbit review lands after the queue starts (submitted in 2099).
qpr() {
  echo "{\"mergeable\":\"MERGEABLE\",\"reviewDecision\":\"$2\",\"headRefOid\":\"abc\"}" >"$FAKE_DIR/pr-$1.json"
  mkdir -p "$FAKE_DIR/api"
  echo "[{\"user\":{\"login\":\"coderabbitai[bot]\"},\"submitted_at\":\"2099-01-01T00:00:00Z\",\"state\":\"$2\"}]" \
    >"$FAKE_DIR/api/repos_o_r_pulls_$1_reviews.json"
}
setup; qpr 20 APPROVED; checks 20 "[{\"name\":\"build\",\"bucket\":\"pass\",\"required\":true},$DEPENDABOT_QUEUED]"
out="$(SLEEP_SCALE=0 REPO=o/r "$Q" 20)"
expect "queue.sh merges past a check nothing requires" "$out" "merged 20
queue done"
expect_none "without ever watching that check" "$FAKE_DIR/stalled"

setup; qpr 21 APPROVED; checks 21 '[{"name":"build","bucket":"fail","required":true}]'
out="$(SLEEP_SCALE=0 REPO=o/r "$Q" 21)"
expect "queue.sh stops on a failing required check" "$out" "STOP 21: CI failing"
expect_none "and does not merge" "$FAKE_DIR/merged-21"

setup; qpr 22 APPROVED; checks 22 '[{"name":"build","bucket":"pending","required":true}]'
out="$(SLEEP_SCALE=0 CHECKS_TIMEOUT=0 REPO=o/r "$Q" 22)"
expect_has "queue.sh gives up on a required check that never finishes" "$out" "STOP 22: required checks still pending"

setup; qpr 23 CHANGES_REQUESTED; checks 23 "$REQ_PASS"
out="$(SLEEP_SCALE=0 REPO=o/r "$Q" 23)"
expect "queue.sh stops on changes requested" "$out" "STOP 23: review state=CHANGES_REQUESTED inline=0"

# qsilent N: a re-review that posts nothing (status "Review completed"); decision CHANGES_REQUESTED
qsilent() {
  echo "{\"mergeable\":\"MERGEABLE\",\"reviewDecision\":\"CHANGES_REQUESTED\",\"headRefOid\":\"abc\"}" >"$FAKE_DIR/pr-$1.json"
  mkdir -p "$FAKE_DIR/api"; echo '[]' >"$FAKE_DIR/api/repos_o_r_pulls_$1_reviews.json"
  echo '{"statuses":[{"context":"CodeRabbit","description":"Review completed"}]}' >"$FAKE_DIR/api/repos_o_r_commits_abc_status.json"
}
setup; qsilent 24; comments 24 "1 2"; checks 24 "$REQ_PASS"
out="$(SLEEP_SCALE=0 REVIEW_WAIT=1 REPO=o/r "$Q" 24)"
expect "queue.sh refuses to resolve unanswered findings" "$out" "STOP 24: review state=CHANGES_REQUESTED inline=2 unanswered"
expect "and asks for no resolve" "$(grep -c resolve "$FAKE_DIR/log")" "0"
setup; qsilent 25; comments 25 "1"; checks 25 "$REQ_PASS"; touch "$FAKE_DIR/fail-api-repos_o_r_pulls_25_comments"
out="$(SLEEP_SCALE=0 REVIEW_WAIT=1 REPO=o/r "$Q" 25 2>/dev/null)"
expect "queue.sh stops when it cannot count them, instead of reading 0" "$out" "STOP 25: could not count unanswered review comments"
expect "and asks for no resolve" "$(grep -c resolve "$FAKE_DIR/log")" "0"

# page2 FILE: FILE's items become page 2, behind a first page of 30 old (2020) items
page2() {
  mv "$1" "${1%.json}.p2.json"
  jq -n '[range(30) | {"id":(.+500),"in_reply_to_id":null,"user":{"login":"coderabbitai[bot]"},"submitted_at":"2020-01-01T00:00:00Z","created_at":"2020-01-01T00:00:00Z","updated_at":"2020-01-01T00:00:00Z","state":"COMMENTED","body":"old"}]' >"$1"
}
setup; qpr 26 APPROVED; checks 26 "$REQ_PASS"; page2 "$FAKE_DIR/api/repos_o_r_pulls_26_reviews.json"
out="$(SLEEP_SCALE=0 REVIEW_WAIT=1 REPO=o/r "$Q" 26)"
expect "queue.sh finds a review on the second page (GitHub returns 30 a page, oldest first)" "$out" "merged 26
queue done"
setup; qpr 27 APPROVED; checks 27 "$REQ_PASS"
echo '[{"id":1,"in_reply_to_id":null,"user":{"login":"coderabbitai[bot]"},"created_at":"2099-01-01T00:00:00Z"}]' >"$FAKE_DIR/api/repos_o_r_pulls_27_comments.json"
page2 "$FAKE_DIR/api/repos_o_r_pulls_27_comments.json"
out="$(SLEEP_SCALE=0 REVIEW_WAIT=1 REPO=o/r "$Q" 27)"
expect "queue.sh counts an inline comment on the second page" "$out" "STOP 27: review state=APPROVED inline=1"
expect_none "and does not merge" "$FAKE_DIR/merged-27"
setup; qpr 28 APPROVED; checks 28 "$REQ_PASS"; touch "$FAKE_DIR/fail-api-repos_o_r_pulls_28_comments"
out="$(SLEEP_SCALE=0 REVIEW_WAIT=1 REPO=o/r "$Q" 28 2>/dev/null)"
expect "queue.sh stops when it cannot read the inline comments, instead of reading 0" "$out" "STOP 28: could not read the review comments"
expect_none "and does not merge" "$FAKE_DIR/merged-28"

echo "CodeRabbit is its exact login, never any login containing it"
setup; comments 54 "1"
jq '. + [{"id":9,"in_reply_to_id":null,"user":{"login":"coderabbit-fan"}}]' "$FAKE_DIR/api/repos_o_r_pulls_54_comments.json" >"$FAKE_DIR/t" \
  && mv "$FAKE_DIR/t" "$FAKE_DIR/api/repos_o_r_pulls_54_comments.json"
expect "unanswered.sh does not count another account's root comment as CodeRabbit's" "$(REPO=o/r "$X/unanswered.sh" 54)" "1"
setup; qpr 29 APPROVED; checks 29 "$REQ_PASS"
jq '. + [{"user":{"login":"coderabbit-fan"},"submitted_at":"2099-01-02T00:00:00Z","state":"CHANGES_REQUESTED","body":""}]' \
  "$FAKE_DIR/api/repos_o_r_pulls_29_reviews.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/api/repos_o_r_pulls_29_reviews.json"
out="$(SLEEP_SCALE=0 REPO=o/r "$Q" 29)"
expect "queue.sh reads CodeRabbit's review, not a later one from a look-alike login" "$out" "merged 29
queue done"
newest="$(sed -n "s/.*The newest CodeRabbit review's body: \`jq -rs '\([^']*\)'.*/\1/p" "$X/../RUNBOOK.md")"
expect "the runbook's newest-review filter is found" "$([ -n "$newest" ] && echo yes)" "yes"
expect "and picks CodeRabbit's body over a later look-alike's" \
  "$(printf '%s\n' '{"user":{"login":"coderabbitai[bot]"},"submitted_at":"2099-01-01T00:00:00Z","body":"findings"}' \
     '{"user":{"login":"coderabbit-fan"},"submitted_at":"2099-01-02T00:00:00Z","body":""}' | jq -rs "$newest")" "findings"
expect "no loose login match is left in the runbook or the scripts" \
  "$(cd "$X/.." && grep -c 'login|test(' RUNBOOK.md queue.sh extras/*.sh | awk -F: '{s+=$2} END{print s}')" "0"

echo "every review and comment read fetches every page"
# Each `gh api` on a reviews or comments list, in the runbook and the scripts (a reply is a POST).
unpaged="$(cd "$X/.." && grep -ohE 'gh api [^`]*' RUNBOOK.md queue.sh extras/*.sh adapters/claude/run.sh bin/mq bin/mqlib.sh \
  | grep -E '/(reviews|comments)' | grep -v '/replies' | grep -v -- '--paginate')"
expect "none reads only the first page" "$unpaged" ""
expect "and the check sees the runbook's reads" "$([ "$(cd "$X/.." && grep -ohE 'gh api [^`]*' RUNBOOK.md | grep -cE '/(reviews|comments).*--paginate')" -ge 3 ] && echo yes || echo no)" "yes"
expect "queue.sh reads every review and comment list through its paginated api_all" \
  "$(grep -E '(pulls|issues)/\$pr/(reviews|comments)' "$X/../queue.sh" | grep -vc 'api_all')" "0"

echo "stacks.sh"
# bp N HEAD BASE: a PR with only the branch names stacks.sh reads.
bp() { echo "{\"headRefName\":\"$2\",\"baseRefName\":\"$3\"}" >"$FAKE_DIR/pr-$1.json"; }
setup; bp 1 a develop; bp 2 b a; bp 3 c b
out="$(REPO=o/r "$X/stacks.sh" 1 2 3)"
expect "a three-level stack is one group, root first" "$out" "stack 1 2 3"

setup; bp 4 a develop; bp 5 b develop
out="$(REPO=o/r "$X/stacks.sh" 4 5)"
expect "independent PRs are each solo" "$out" "solo 4
solo 5"

setup; bp 6 a develop; bp 7 b a; bp 8 c develop
out="$(REPO=o/r "$X/stacks.sh" 8 7 6)"
expect "a mixed list keeps list order of the roots, chains from the root regardless of order given" "$out" "solo 8
stack 6 7"

setup; bp 9 a develop; bp 10 b a
out="$(REPO=o/r "$X/stacks.sh" 10)"
expect "a child whose base is not in the list is solo" "$out" "solo 10"

echo "round cap (rounds.sh, MAX_ROUNDS)"
# findings N REVIEW_ID BODY [REPLY]: a CodeRabbit root inline comment in review REVIEW_ID, optionally answered
FIND=""; findings_reset() { FIND=""; }
add_find() { FIND="${FIND:+$FIND,}{\"id\":$1,\"user\":{\"login\":\"coderabbitai[bot]\"},\"in_reply_to_id\":null,\"pull_request_review_id\":$2,\"body\":\"$3\"}"; }
add_reply() { FIND="${FIND:+$FIND,}{\"id\":$1,\"user\":{\"login\":\"owner\"},\"in_reply_to_id\":$2,\"pull_request_review_id\":0,\"body\":\"fixed\"}"; }
write_find() { echo "[$FIND]" >"$FAKE_DIR/api/repos_o_r_pulls_$1_comments.json"; echo '[{"id":10,"user":{"login":"coderabbitai[bot]"}},{"id":20,"user":{"login":"coderabbitai[bot]"}}]' >"$FAKE_DIR/api/repos_o_r_pulls_$1_reviews.json"; }
setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Major** · y"; add_reply 3 1; write_find 50
expect "rounds counts reviews with findings, majors the latest review's, unanswered the roots with no reply" "$(REPO=o/r "$X/rounds.sh" 50)" "rounds=2 majors=1 unanswered=1"

setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Minor** · y"; write_find 51
pr 51 CHANGES_REQUESTED; checks 51 "$REQ_PASS"
out="$(MAX_ROUNDS=2 REPO=o/r "$X/fullreview.sh" 51 "$SINCE")"
expect_has "at the cap with no Major the stop says to file issues, not to fix" "$out" "FINAL majors=0: file one issue per finding"
out="$(MAX_ROUNDS=5 REPO=o/r "$X/fullreview.sh" 51 "$SINCE")"
expect_has "below the cap the stop shows the round" "$out" "round=2/5"

setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Major** · y"; write_find 52
pr 52 CHANGES_REQUESTED; checks 52 "$REQ_PASS"
out="$(MAX_ROUNDS=2 REPO=o/r "$X/fullreview.sh" 52 "$SINCE")"
expect_has "at the cap with a Major only the Majors are fixed; the rest become issues" "$out" "FINAL majors=1: fix ONLY the Major/Critical findings"

setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Minor** · y"; write_find 53; echo 0 >"$FAKE_DIR/stamp"
pr 53 CHANGES_REQUESTED; checks 53 "$REQ_PASS"
out="$(MAX_ROUNDS=2 REPO=o/r "$X/nextpr.sh" 53 3600)"
expect_has "at the cap with unanswered findings nextpr stops without spending a review" "$out" "round cap 2 reached, 2 findings unanswered"
expect "and asks for no review" "$(grep -c 'pr comment 53' "$FAKE_DIR/log")" "0"

setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Minor** · y"; add_reply 3 1; add_reply 4 2; write_find 54; echo 0 >"$FAKE_DIR/stamp"
pr 54 CHANGES_REQUESTED; checks 54 "$REQ_PASS"; echo '{"reviews":[],"comments":[],"reviewDecision":"APPROVED","headRefOid":"abc","baseRefName":"develop"}' >"$FAKE_DIR/pr-54.json"
out="$(MAX_ROUNDS=2 REPO=o/r "$X/nextpr.sh" 54 3600)"
expect_has "at the cap with every finding answered the PR is resolved and merged" "$out" "merged 54"
expect "without a full review being requested" "$(grep -c 'full review' "$FAKE_DIR/log")" "0"
expect_has "CodeRabbit is asked to resolve" "$(cat "$FAKE_DIR/log")" "pr comment 54"

setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Major** · y"; add_reply 3 1; add_reply 4 2; write_find 55; echo 0 >"$FAKE_DIR/stamp"
pr 55 CHANGES_REQUESTED; checks 55 "$REQ_PASS"; fresh 55
out="$(MAX_ROUNDS=2 REPO=o/r "$X/nextpr.sh" 55 3600)"
expect "at the cap with a Major answered a further review is requested (rounds go on until no Major)" "$(grep -c 'pr comment 55' "$FAKE_DIR/log")" "1"

# Hardening from main applied to the port's round cap: exact login, every page, and no 0 from a failed read.
setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Major** · y"; write_find 56
jq '. + [{"id":7,"user":{"login":"coderabbit-fan"},"in_reply_to_id":null,"pull_request_review_id":30,"body":"Major** · z"}]' "$FAKE_DIR/api/repos_o_r_pulls_56_comments.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/api/repos_o_r_pulls_56_comments.json"
jq '. + [{"id":30,"user":{"login":"coderabbit-fan"},"submitted_at":"2099-01-02T00:00:00Z"}]' "$FAKE_DIR/api/repos_o_r_pulls_56_reviews.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/api/repos_o_r_pulls_56_reviews.json"
expect "rounds.sh counts only CodeRabbit's exact login, never a look-alike's comments or review" "$(REPO=o/r "$X/rounds.sh" 56)" "rounds=2 majors=1 unanswered=2"
setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; write_find 57; page2 "$FAKE_DIR/api/repos_o_r_pulls_57_comments.json"
expect "rounds.sh reads the comments' later pages (30 on page 1, 1 on page 2)" "$(REPO=o/r "$X/rounds.sh" 57 | grep -o 'unanswered=[0-9]*')" "unanswered=31"
for what in comments reviews; do
  setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_reply 2 1; write_find 58; touch "$FAKE_DIR/fail-api-repos_o_r_pulls_58_$what"
  out="$(REPO=o/r "$X/rounds.sh" 58)"; rc=$?
  expect "rounds.sh prints nothing when the $what cannot be read, never a 0" "$rc:$out" "1:"
  pr 58 CHANGES_REQUESTED; checks 58 "$REQ_PASS"; echo 0 >"$FAKE_DIR/stamp"
  out="$(MAX_ROUNDS=1 REPO=o/r "$X/nextpr.sh" 58 3600)"
  expect_has "so nextpr.sh stops without asking ($what)" "$out" "STOP 58: could not count review rounds"
  expect "and neither resolves nor asks for a review ($what)" "$(grep -c 'pr comment 58' "$FAKE_DIR/log")" "0"
done
setup; pr 59 APPROVED; checks 59 "$REQ_PASS"; comments 59 "1"
out="$(FINAL_RESOLVE=1 REPO=o/r "$X/fullreview.sh" 59 "$SINCE")"
expect "the final round's resolve is refused while a finding is unanswered" "$out" "STOP 59: review state=CHANGES_REQUESTED inline=1 unanswered"
expect "and asks for no resolve" "$(grep -c resolve "$FAKE_DIR/log")" "0"

setup; pr 8 none CHANGES_REQUESTED develop "Your included review limit is currently reached under our Fair Usage Limits Policy. Your next included review will be available in 3600 seconds."; checks 8 "$REQ_PASS"
out="$("$X/fullreview.sh" 8 "$SINCE")"
expect_has "the Fair Usage wording is read as a rate limit, not as no review" "$out" "rate limited"

echo "extra checks (checks.sh)"
# Each case runs through both scripts that wait: fullreview.sh and queue.sh.
Q="$X/../queue.sh"
GATE_WF="jobs:
  ios:
    runs-on: macos-15
  # \`iOS gate\` reports the result
  ios-gate:
    name: \${{ github.event.pull_request.draft && 'iOS gate (draft, not run)' || 'iOS gate' }}
    steps:
      - name: x"
workflow() { jq -n --arg t "$1" '{data:{repository:{object:{entries:[{name:"README",object:{}},{name:"ci.yml",object:{text:$t}}]}}}}' >"$FAKE_DIR/graphql.json"; }
GATE_PASS='{"name":"iOS gate","bucket":"pass","required":false}'
DRAFT_GATE='{"name":"iOS gate (draft, not run)","bucket":"pass","required":false}'
BUILD_PASS='{"name":"build","bucket":"pass","required":true}'
gate_is() { echo "{\"name\":\"iOS gate\",\"bucket\":\"$1\",\"required\":false}"; }
# gpr N: an approved PR both scripts can read
gpr() { qpr "$1" APPROVED; cp "$FAKE_DIR/api/repos_o_r_pulls_$1_reviews.json" "$FAKE_DIR/api/repos_owner_app_pulls_$1_reviews.json"; jq '. + {baseRefName:"develop", comments:[], reviews:[{author:{login:"coderabbitai"},submittedAt:"2099-01-01T00:00:00Z",state:"APPROVED",commit:{oid:"abc"}}]}' "$FAKE_DIR/pr-$1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-$1.json"; }
wait_with() { # script pr
  case "$1" in
    queue) SLEEP_SCALE=0 REPO="${REPO_-owner/app}" "$Q" "$2" ;;
    *) REPO="${REPO_-owner/app}" "$X/fullreview.sh" "$2" "$SINCE" ;;
  esac 2>&1
}
for via in fullreview queue; do
  setup; gpr 90; workflow "$GATE_WF"
  checks 90 "[$BUILD_PASS,$DRAFT_GATE]" 1; checks 90 "[$BUILD_PASS,$DRAFT_GATE]" 2; checks 90 "[$BUILD_PASS,$(gate_is pending)]" 3; checks 90 "[$BUILD_PASS,$(gate_is pending)]" 4; checks 90 "[$BUILD_PASS,$GATE_PASS]" 5
  out="$(wait_with $via 90)"
  expect_has "$via: a missing, then pending, gate is waited for until it passes" "$out" "merged 90"
  expect "$via: it kept asking until then" "$(( $(grep -c 'pr checks 90' "$FAKE_DIR/log") >= 5 ))" "1"
  expect_has "$via: the definition is read from the PR's own base branch" "$(cat "$FAKE_DIR/log")" "develop:.github/workflows"
  expect "$via: and read once" "$(grep -c 'api graphql' "$FAKE_DIR/log")" "1"

  setup; gpr 91; workflow "$GATE_WF"; checks 91 "[$BUILD_PASS,$DRAFT_GATE]"
  out="$(CHECKS_TIMEOUT=1 wait_with $via 91)"
  expect_has "$via: the draft-named gate never satisfies it" "$out" "STOP 91: required checks still pending after 1s (iOS gate: missing)"
  expect_none "$via: and nothing merges" "$FAKE_DIR/merged-91"

  for b in fail cancel; do
    setup; gpr 92; workflow "$GATE_WF"; checks 92 "[$BUILD_PASS,$(gate_is $b)]"
    expect_has "$via: a gate that ended as $b stops the queue" "$(wait_with $via 92)" "STOP 92: CI failing (iOS gate)"
    expect_none "$via: and nothing merges ($b)" "$FAKE_DIR/merged-92"
  done

  setup; gpr 93; workflow "$GATE_WF"; checks 93 "[$BUILD_PASS,$(gate_is skipping)]"
  expect_has "$via: a skipped gate is not a pass" "$(CHECKS_TIMEOUT=1 wait_with $via 93)" "STOP 93: required checks still pending"

  setup; gpr 94; workflow "jobs:
  ios:
    # name: iOS gate
    name: ios
    steps:
      - name: iOS gate
      - id: x
        name: iOS gate"; checks 94 "[$BUILD_PASS]"
  expect_has "$via: a base that has the name only in a comment or a step does not stall" "$(wait_with $via 94)" "merged 94"
  setup; gpr 95; checks 95 "[$BUILD_PASS]"
  expect_has "$via: nor does a base with no workflows" "$(wait_with $via 95)" "merged 95"

  setup; gpr 96; workflow "$GATE_WF"; checks 96 "[$BUILD_PASS]"
  expect_has "$via: another repo is not made to wait" "$(REPO_=o/r wait_with $via 96)" "merged 96"
  expect "$via: and makes no extra call" "$(grep -c 'api graphql' "$FAKE_DIR/log")" "0"
  setup; gpr 97; workflow "$GATE_WF"; checks 97 "[$BUILD_PASS]"
  expect_has "$via: EXTRA_CHECKS sets the list for any repo" "$(EXTRA_CHECKS='other|iOS gate' CHECKS_TIMEOUT=1 REPO_=o/r wait_with $via 97)" "(iOS gate: missing)"
  expect_has "$via: and empty switches it off" "$(EXTRA_CHECKS='' wait_with $via 97)" "merged 97"

  setup; gpr 98; workflow "$GATE_WF"; checks 98 "[$BUILD_PASS]"; echo 2 >"$FAKE_DIR/flaky-graphql"
  expect_has "$via: a failed definition lookup is not 'not defined'" "$(CHECKS_TIMEOUT=1 wait_with $via 98)" "STOP 98: required checks still pending"
  expect_none "$via: so nothing merges" "$FAKE_DIR/merged-98"

  setup; gpr 99; checks 99 '[{"name":"build","bucket":"fail","required":true}]'; echo 3 >"$FAKE_DIR/flaky-checks-99"
  expect_has "$via: failed check reads are asked again, not read as green" "$(wait_with $via 99)" "STOP 99: CI failing"
  setup; gpr 100; checks 100 "[$BUILD_PASS]"; echo 99 >"$FAKE_DIR/flaky-checks-100"
  expect_has "$via: GitHub staying unreachable stops" "$(NET_FAIL_MAX=3 wait_with $via 100)" "STOP 100: GitHub unreachable"
  expect_none "$via: and nothing merges then" "$FAKE_DIR/merged-100"
  setup; gpr 101; workflow "$GATE_WF"; checks 101 "[$BUILD_PASS,$GATE_PASS]"; echo 2 >"$FAKE_DIR/flaky-checks-101"
  expect_has "$via: a short drop is ridden out" "$(wait_with $via 101)" "merged 101"

  setup; gpr 102; checks 102 "[$DEPENDABOT_QUEUED]"
  expect_has "$via: a repo that requires no check still merges" "$(REPO_=o/r wait_with $via 102)" "merged 102"
  setup; gpr 103; checks 103 "[]"
  expect_has "$via: so does one with no checks at all" "$(REPO_=o/r wait_with $via 103)" "merged 103"
  setup; gpr 104; workflow "$GATE_WF"; checks 104 "[]"
  expect_has "$via: but no checks yet is not a gate that passed" "$(CHECKS_TIMEOUT=1 wait_with $via 104)" "(iOS gate: missing)"

  setup; gpr 105; checks 105 "[$BUILD_PASS]"; lone="$(mktemp -d)"; TMPS+=("$lone"); cp "$Q" "$X"/*.sh "$lone/"
  expect_has "$via: works from the flat run copy" "$(Q="$lone/queue.sh" X="$lone" wait_with $via 105)" "merged 105"
  rm -f "$lone/checks.sh" "$FAKE_DIR/merged-105"
  out="$(Q="$lone/queue.sh" X="$lone" wait_with $via 105)"; rc=$?
  expect_has "$via: a copy without checks.sh stops" "$out" "STOP 105: checks.sh missing in $lone"
  expect "$via: with a non-zero exit" "$rc" "1"
  expect_none "$via: and merges nothing" "$FAKE_DIR/merged-105"
done

# The default deadlines, on a clock the pause moves by ten minutes.
tick() { SECONDS=$((SECONDS + 600)); }
timeout_of() { (unset CHECKS_TIMEOUT; . "$X/checks.sh"; SECONDS=0; wait_required_checks "$1" "$2" tick); }
setup; gpr 106; workflow "$GATE_WF"; checks 106 '[{"name":"build","bucket":"pending","required":true}]'
expect_has "the default wait stays 90 minutes where no extra check applies" "$(timeout_of 106 o/r)" "after 5400s"
expect_has "and is 3 hours where one does (75 min of ios plus the wait for a runner)" "$(timeout_of 106 owner/app)" "after 10800s"
workflow "jobs: {}"
expect_has "The default keeps 90 minutes until its base defines the gate" "$(timeout_of 106 owner/app)" "after 5400s"

echo
echo "listprs.py and AUTO_REFILL"
lp() { REPO=o/r BASE_BRANCH=develop "$X/listprs.py" "$@"; }
setup
cat >"$FAKE_DIR/prs.json" <<'J'
[{"number":9,"headRefName":"h9","baseRefName":"develop","author":{"login":"alice"}},
 {"number":3,"headRefName":"h3","baseRefName":"develop","author":{"login":"app/dependabot","is_bot":true}},
 {"number":5,"headRefName":"h5","baseRefName":"develop","author":{"login":"bob"}},
 {"number":6,"headRefName":"h6","baseRefName":"h5","author":{"login":"bob"}}]
J
expect "every open human PR in number order, a stacked child after its parent, bot PRs left out" "$(lp)" "5 base:6 6 9"
expect "--skip leaves out PRs already run, and what stacks on them" "$(lp --skip 5,6)" "9"
printf '9 # held: waiting on a migration\n' >"$FAKE_DIR/holds"
expect "HOLDS leaves out the numbers listed in the file" "$(HOLDS="$FAKE_DIR/holds" lp)" "5 base:6 6"
expect "PRIORITY goes first, with the PRs it stacks on pulled ahead" "$(PRIORITY=6 REPO=o/r BASE_BRANCH=develop "$X/listprs.py")" "5 base:6 6 9"
expect "a stacked child of a left-out PR stays out too" "$(HOLDS="$FAKE_DIR/holds" lp --skip 5)" ""

setup; echo '[{"number":1,"headRefName":"h1","baseRefName":"develop","author":{"login":"alice"}}]' >"$FAKE_DIR/prs.json"
pr 1 APPROVED APPROVED develop; fresh 1; checks 1 "$REQ_PASS"; echo 0 >"$FAKE_DIR/stamp"
out="$(AUTO_REFILL=1 WINDOW=0 REVIEW_WAIT=1 BASE_BRANCH=develop "$X/fullqueue.sh" 2>&1)"
expect_has "AUTO_REFILL with no steps starts from the open PRs" "$out" "merged 1"
expect_has "and finishes once no PR is left" "$out" "all done"

setup; echo '[]' >"$FAKE_DIR/prs.json"
out="$(AUTO_REFILL=1 BASE_BRANCH=develop "$X/fullqueue.sh" 2>&1)"
expect_has "AUTO_REFILL with no open PR asks again, finds none, and is done" "$out" "all done"

setup; echo '[{"number":2,"headRefName":"h2","baseRefName":"main","author":{"login":"alice"}}]' >"$FAKE_DIR/prs.json"
pr 2 APPROVED APPROVED main; fresh 2; checks 2 "$REQ_PASS"; echo 0 >"$FAKE_DIR/stamp"
out="$(unset BASE_BRANCH; AUTO_REFILL=1 WINDOW=0 REVIEW_WAIT=1 "$X/fullqueue.sh" 2>&1)"
expect_has "AUTO_REFILL with no BASE_BRANCH lists against the repo's default branch (main), not develop" "$out" "merged 2"

for when in start refill; do
  setup; echo '[]' >"$FAKE_DIR/prs.json"; touch "$FAKE_DIR/fail-list"
  if [ "$when" = start ]; then steps=(); else steps=(base:77); pr 77 none APPROVED develop; fi
  out="$(AUTO_REFILL=1 BASE_BRANCH=develop "$X/fullqueue.sh" ${steps[@]+"${steps[@]}"} 2>&1)"; rc=$?
  expect_has "AUTO_REFILL stops when the open PRs cannot be listed ($when), instead of finishing" "$out" "STOP list: could not list the open PRs"
  expect "with a non-zero exit ($when)" "$rc" "1"
  expect_has "and records a stop, never done ($when)" "$(cat "$FAKE_DIR/last-exit")" "status=stopped"
done

# ---- mq, the Claude adapter, the lock ----------------------------------------------------
SKILL_DIR="$(dirname "$X")"
ADAPTER="$SKILL_DIR/adapters/claude/run.sh"
MQ="$SKILL_DIR/bin/mq"
LIB="$SKILL_DIR/bin/mqlib.sh"
mq_setup() {
  setup
  mkdir -p "$FAKE_DIR/profiles" "$FAKE_DIR/wt"
  git init -q "$FAKE_DIR/wt"
  cp "$HERE/fake-claude" "$FAKE_DIR/bin/claude"; chmod +x "$FAKE_DIR/bin/claude"
  printf '#!/bin/bash\n' >"$FAKE_DIR/bin/osascript"; chmod +x "$FAKE_DIR/bin/osascript"   # no real banners
  printf 'REPO=o/r\nBASE_BRANCH=develop\nBUILD_ALLOW="./gradlew:*"\nCOPY_FILES=""\n' >"$FAKE_DIR/profiles/mq-test.env"
  export MQ_PROFILE_DIR="$FAKE_DIR/profiles" MQ_STATE_HOME="$FAKE_DIR/state" MQ_CACHE_HOME="$FAKE_DIR/cache" \
    MQ_WORKTREE="$FAKE_DIR/wt" MQ_WATCH_INTERVAL=1 LOCK_WAIT=20 WINDOW=0 MQ_RUN_TIMEOUT=20 MQ_KILL_GRACE=2 \
    FAKE_CLAUDE_OUTCOME=ok
  unset FAKE_CLAUDE_SLEEP FAKE_CLAUDE_VERSION MQ_LOCK_BREAK_BARRIER REPO_DIR FAKE_CLAUDE_PROPOSE FAKE_CLAUDE_PROPOSE_CALL FAKE_CLAUDE_REPORT_FIRST FAKE_CLAUDE_OUTCOME_1 FAKE_CLAUDE_OUTCOME_2
  STATE_DIR="$FAKE_DIR/state/mq-test"; mkdir -p "$STATE_DIR"
}
claude_calls() { cat "$FAKE_DIR/claude-count" 2>/dev/null || echo 0; }
# rec_stop "STOP N: reason": the record a queue leaves when it stops there
rec_stop() { printf 'status=stopped\npid=999999\nat=2026-12-12T00:00:00Z\nstop=%s\nremaining=%s\n' "$1" "${2:-}" >"$STATE_DIR/last-exit"; }
rec_done() { printf 'status=done\npid=999999\nat=2026-12-12T00:00:00Z\nstop=\nremaining=\n' >"$STATE_DIR/last-exit"; }
# stop_event "STOP N: reason" [LEFT]: the record, then the adapter on the queue's message, which
# fullqueue.sh always writes as the stop line plus " (left: <remaining>)"
stop_event() { rec_stop "$1" "${2:-}"; "$ADAPTER" mq-test "$1 (left: ${2:-})" </dev/null; }
# skill_copy: a copy of the skill whose scripts a test may replace, in SKILL_COPY. Called in this
# shell, never in $(…): the EXIT trap removes only what this shell's TMPS holds.
skill_copy() { SKILL_COPY="$(mktemp -d)"; TMPS+=("$SKILL_COPY"); cp -R "$SKILL_DIR/." "$SKILL_COPY/"; }
# holder NAME HOLD: takes the profile lock, logs "start NAME"/"end NAME" around a HOLD-second hold
holder() {
  bash -c '. "$1"; load_profile mq-test; take_lock || { echo "nolock $2" >>"$FAKE_DIR/lock.log"; exit 1; }
    echo "start $2" >>"$FAKE_DIR/lock.log"; sleep "$3"; echo "end $2" >>"$FAKE_DIR/lock.log"; release_lock' _ "$LIB" "$1" "$2"
}

echo "adapter: run.sh"
mq_setup
stop_event "STOP 12: CI failing" "12 13"
expect "one claude run for one stop" "$(claude_calls)" "1"
args="$(cat "$FAKE_DIR/claude-args-1")"
expect_has "the first strike runs on the cheap model" "$args" "haiku"
expect_has "with the adapter's allowlist" "$args" "--settings"
expect "and no settings file but that one (no user, project or local settings)" \
  "$(grep -A1 -x -- '--setting-sources' "$FAKE_DIR/claude-args-1" | sed -n 2p | wc -c | tr -d ' ')" "1"
expect_has "and no MCP servers" "$args" "--strict-mcp-config"
expect_has "in dontAsk mode, which denies what is not allowed" "$args" "dontAsk"
expect "never bypassing permissions" "$(grep -ci 'bypass\|dangerously' "$FAKE_DIR/claude-args-1" "$STATE_DIR/run-settings.json" | awk -F: '{s+=$2} END{print s}')" "0"
prompt="$(cat "$FAKE_DIR/claude-prompt-1")"
expect_has "the prompt is RUNBOOK.md" "$prompt" "# Merge-queue runbook"
expect_has "and names the profile, the event and the model" "$prompt" "EVENT=stop PROFILE=mq-test MODEL=haiku"
expect_has "and the stop line" "$prompt" "STOP 12: CI failing"
expect_has "and where to propose a restart, instead of starting one" "$prompt" "write its steps to $STATE_DIR/restart.steps"
expect_has "the allowlist adds the profile's build command" "$(cat "$STATE_DIR/run-settings.json")" "Bash(./gradlew:*)"
expect "and lets a run use mq status only, never mq start or mq add" \
  "$(jq -r '.permissions.allow[]|select(startswith("Bash(mq"))' "$STATE_DIR/run-settings.json")" "Bash(mq status:*)"
expect_has "the adapter writes one line to runs.log" "$(cat "$STATE_DIR/runs.log")" "event=stop pr=12 model=haiku attempt=1 outcome=ok"
expect_has "the report from the run lands in state.md" "$(cat "$STATE_DIR/state.md")" "ready-to-restart: yes"
expect_has "the run is told where mq is" "$(cat "$FAKE_DIR/claude-env-1")" "PATH_HAS_MQ=yes"
expect_has "and its gh calls go to the profile's repository" "$(cat "$FAKE_DIR/claude-env-1")" "GH_REPO=o/r"
expect_has "the event, message and model are in its environment, as RUNBOOK says" "$(cat "$FAKE_DIR/claude-env-1")" "EVENT=stop MESSAGE=STOP 12: CI failing (left: 12 13) MODEL=haiku"
expect_has "every notification is also written to notify.log" "$(cat "$STATE_DIR/notify.log")" "Merge queue mq-test: STOP 12: CI failing"

echo "adapter: a stale event runs nothing"
mq_setup; rec_done
"$ADAPTER" mq-test "STOP 12: CI failing (left: 12)" </dev/null
expect "a stop event when the record says DONE starts no run" "$(claude_calls)" "0"
expect_has "and says why in state.md" "$(cat "$STATE_DIR/state.md")" "STALE: STOP 12: CI failing"
expect_has "and in runs.log" "$(cat "$STATE_DIR/runs.log")" "outcome=stale"
mq_setup; rec_stop "STOP 8: merge refused" "8 9"
"$ADAPTER" mq-test "STOP 7: CI failing (left: 7 8 9)" </dev/null
expect "a stop on PR A delivered after the queue stopped on PR B starts no run" "$(claude_calls)" "0"
mq_setup; rec_stop "STOP 7: CI failing" "7"
"$ADAPTER" mq-test "STOP 7: CI failing before review (no review spent) (left: 7)" </dev/null
expect "nor does another stop line on the same PR" "$(claude_calls)" "0"
mq_setup; rec_stop "STOP 7: CI failing" "7 9"
"$ADAPTER" mq-test "STOP 7: CI failing (left: 7 8)" </dev/null
expect "nor a stop on the same PR and reason whose steps left are not the record's" "$(claude_calls)" "0"
expect_has "and the STALE line names the record's steps" "$(cat "$STATE_DIR/state.md")" "(left: 7 9)), not this stop"
mq_setup; rec_stop "STOP 7: CI failing" "7 9"
"$ADAPTER" mq-test "STOP 7: CI failing (left: 7 9 10)" </dev/null
expect "nor one whose list only starts with the record's" "$(claude_calls)" "0"
mq_setup; rec_stop "STOP 7: CI failing" "7 9"
"$ADAPTER" mq-test "STOP 7: CI failing" </dev/null
expect "nor the stop line without its steps left" "$(claude_calls)" "0"

echo "adapter: model escalation by strikes"
mq_setup
for _ in 1 2; do stop_event "STOP 30: CI failing"; done
expect "strikes 0 and 1 run on haiku" "$(grep -lx haiku "$FAKE_DIR/claude-args-1" "$FAKE_DIR/claude-args-2" | wc -l | tr -d ' ')" "2"
stop_event "STOP 30: CI failing"
expect_has "strike 2 runs on opus" "$(cat "$FAKE_DIR/claude-args-3")" "opus"
stop_event "STOP 30: CI failing"
expect "strike 3 is blocked without a run" "$(claude_calls)" "3"
expect_has "and writes BLOCKED for a person" "$(cat "$STATE_DIR/state.md")" "BLOCKED: PR 30 stopped the queue 3 times"

echo "adapter: strikes are read under the lock"
mq_setup; export FAKE_CLAUDE_SLEEP=2
printf 'ts=x event=stop pr=80 model=haiku attempt=1 outcome=ok\nts=x event=stop pr=80 model=haiku attempt=1 outcome=ok\n' >"$STATE_DIR/runs.log"
rec_stop "STOP 80: CI failing"
"$ADAPTER" mq-test "STOP 80: CI failing (left: )" </dev/null & a=$!
sleep 0.5
"$ADAPTER" mq-test "STOP 80: CI failing (left: )" </dev/null & b=$!
wait "$a" "$b"
expect "an event that waited for the third strike's run sees it, and blocks instead of running" "$(claude_calls)" "1"
expect_has "the first ran on opus" "$(cat "$FAKE_DIR/claude-args-1")" "opus"
expect_has "the second wrote BLOCKED" "$(cat "$STATE_DIR/state.md")" "BLOCKED: PR 80 stopped the queue 3 times"
unset FAKE_CLAUDE_SLEEP

echo "adapter: needs-advice escalates once, then blocks"
mq_setup; export FAKE_CLAUDE_OUTCOME=needs-advice
stop_event "STOP 20: review state=CHANGES_REQUESTED inline=1"
expect "haiku then opus: two runs for one event" "$(claude_calls)" "2"
expect_has "the second is on opus" "$(cat "$FAKE_DIR/claude-args-2")" "opus"
expect_has "runs.log records the escalation as attempt 2" "$(cat "$STATE_DIR/runs.log")" "pr=20 model=opus attempt=2 outcome=needs-advice"
expect_has "opus returning needs-advice blocks" "$(cat "$STATE_DIR/state.md")" "BLOCKED: opus returned needs-advice"
stop_event "STOP 20: review state=CHANGES_REQUESTED inline=1"
expect "the next stop after opus's needs-advice blocks without a run" "$(claude_calls)" "2"
stop_event "STOP 20: review state=CHANGES_REQUESTED inline=1"
expect "and so does the one after it: a run-less BLOCKED is not the last run" "$(claude_calls)" "2"
expect "and no run-less BLOCKED counts as a strike" "$(grep -c 'BLOCKED: opus returned needs-advice\|BLOCKED: PR 20 stopped the queue 1 times' "$STATE_DIR/state.md")" "3"
mq_setup; export FAKE_CLAUDE_OUTCOME=ok
for _ in 1 2 3; do stop_event "STOP 31: CI failing"; done
stop_event "STOP 31: CI failing"; stop_event "STOP 31: CI failing"
expect "after three strikes every later stop blocks, none runs" "$(claude_calls)" "3"
expect "and each says three strikes, not more" "$(grep -c 'BLOCKED: PR 31 stopped the queue 3 times' "$STATE_DIR/state.md")" "2"
mq_setup; rec_done; export FAKE_CLAUDE_OUTCOME=needs-advice
"$ADAPTER" mq-test "Merge queue: all done" </dev/null
expect "a done run that needs advice runs again too" "$(claude_calls)" "2"
expect_has "and the second attempt is on opus, not the cheap model again" "$(cat "$FAKE_DIR/claude-args-2")" "opus"
export FAKE_CLAUDE_OUTCOME=ok

echo "adapter: needs-user blocks at once"
mq_setup; export FAKE_CLAUDE_OUTCOME=needs-user
stop_event "STOP 21: merge refused"
expect "one run, no escalation" "$(claude_calls)" "1"
expect_has "the question goes to state.md as BLOCKED" "$(cat "$STATE_DIR/state.md")" "BLOCKED: which branch should win?"
export FAKE_CLAUDE_OUTCOME=ok

echo "adapter: a run must leave a report"
mq_setup; export FAKE_CLAUDE_OUTCOME=silent
stop_event "STOP 22: CI failing"
expect_has "a run that exits 0 and writes nothing is no success" "$(cat "$STATE_DIR/runs.log")" "outcome=no-report"
expect_has "it blocks for a person" "$(cat "$STATE_DIR/state.md")" "exited without a report"
mq_setup; export FAKE_CLAUDE_OUTCOME=stale
stop_event "STOP 23: CI failing"
expect_has "a run that found the event stale and said so is fine" "$(cat "$STATE_DIR/runs.log")" "outcome=stale"
expect "and blocks nothing" "$(grep -c '^BLOCKED' "$STATE_DIR/state.md")" "0"
export FAKE_CLAUDE_OUTCOME=ok

echo "adapter: done runs on haiku and carries the done prompt"
mq_setup; rec_done
"$ADAPTER" mq-test "Merge queue: all done" </dev/null
expect_has "done is a haiku run" "$(cat "$FAKE_DIR/claude-args-1")" "haiku"
expect_has "and says so in the prompt" "$(cat "$FAKE_DIR/claude-prompt-1")" "EVENT=done"

echo "adapter: the worktree must be a checkout"
mq_setup; mkdir -p "$FAKE_DIR/not-a-repo"; export REPO_DIR="$FAKE_DIR/not-a-repo" MQ_WORKTREE="$FAKE_DIR/new-wt"
stop_event "STOP 24: CI failing"
expect "a worktree that cannot be created starts no run" "$(claude_calls)" "0"
expect_has "and blocks with what failed" "$(cat "$STATE_DIR/state.md")" "could not prepare its worktree: git fetch in $FAKE_DIR/not-a-repo failed"
expect_none "with no stand-in directory made for it" "$FAKE_DIR/new-wt/.git"
unset REPO_DIR
mq_setup; mkdir -p "$FAKE_DIR/wt/plain"; export MQ_WORKTREE="$FAKE_DIR/wt/plain"   # inside another repo
stop_event "STOP 25: CI failing"
expect "an existing MQ_WORKTREE that is not a checkout of its own starts no run either" "$(claude_calls)" "0"
expect_has "and says so" "$(cat "$STATE_DIR/state.md")" "is not a git checkout"

echo "adapter: an unfinished merge left in the worktree does not block later events"
mq_setup
G=(git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=develop)
"${G[@]}" init -q --bare "$FAKE_DIR/origin.git"
"${G[@]}" clone -q "$FAKE_DIR/origin.git" "$FAKE_DIR/main" 2>/dev/null
( cd "$FAKE_DIR/main" && echo base >f && "${G[@]}" add f && "${G[@]}" commit -qm base && "${G[@]}" push -q origin HEAD:develop \
  && "${G[@]}" checkout -qb side && echo side >f && "${G[@]}" commit -qam side && "${G[@]}" push -q origin side \
  && "${G[@]}" checkout -q develop && echo other >f && "${G[@]}" commit -qam other && "${G[@]}" push -q origin develop )
export REPO_DIR="$FAKE_DIR/main" MQ_WORKTREE="$FAKE_DIR/runs-wt"
"${G[@]}" -C "$REPO_DIR" worktree add -q --detach "$MQ_WORKTREE" origin/side
"${G[@]}" -C "$MQ_WORKTREE" merge -q origin/develop >/dev/null 2>&1   # conflicts, as a run would leave it
expect "the setup leaves a conflicted merge" "$("${G[@]}" -C "$MQ_WORKTREE" ls-files -u | wc -l | tr -d ' ')" "3"
stop_event "STOP 27: merge conflict with base" "27"
expect "the next event still starts its run" "$(claude_calls)" "1"
expect "after the merge was aborted" "$(test -e "$("${G[@]}" -C "$MQ_WORKTREE" rev-parse --path-format=absolute --git-path MERGE_HEAD)" && echo merging || echo clean)" "clean"
expect "on the base branch" "$("${G[@]}" -C "$MQ_WORKTREE" rev-parse HEAD)" "$("${G[@]}" -C "$REPO_DIR" rev-parse origin/develop)"
saved="$(find "$STATE_DIR/interrupted" -name diff.patch 2>/dev/null | head -1)"
expect_has "with the interrupted diff saved under the state" "$(cat "$saved" 2>/dev/null)" "+<<<<<<<"
expect_has "and the commit it was on" "$(cat "$(dirname "$saved")/branch" 2>/dev/null)" "$("${G[@]}" -C "$REPO_DIR" rev-parse origin/side)"
expect_has "and state.md says so, without blocking" "$(cat "$STATE_DIR/state.md")" "RECOVERED: $MQ_WORKTREE held an unfinished operation (MERGE_HEAD unmerged-paths)"
expect "nothing BLOCKED" "$(grep -c '^BLOCKED' "$STATE_DIR/state.md")" "0"
rm -rf "$STATE_DIR/interrupted"
echo dirty >"$MQ_WORKTREE/f"; echo mine >"$MQ_WORKTREE/notes.txt"
stop_event "STOP 28: CI failing" "28"
expect "uncommitted edits in a worktree named by MQ_WORKTREE start no run" "$(claude_calls)" "1"
expect_has "and block, naming the files" "$(grep '^BLOCKED' "$STATE_DIR/state.md")" "notes.txt"
expect "the edits are left as they are" "$(cat "$MQ_WORKTREE/f") $(cat "$MQ_WORKTREE/notes.txt")" "dirty mine"
expect_none "and nothing is saved or discarded for them" "$STATE_DIR/interrupted"
unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

# a repo with origin/develop and a side branch that conflicts with it, for the recovery tests
conflict_repo() {
  G=(git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=develop)
  "${G[@]}" init -q --bare "$FAKE_DIR/origin.git"
  "${G[@]}" clone -q "$FAKE_DIR/origin.git" "$FAKE_DIR/main" 2>/dev/null
  ( cd "$FAKE_DIR/main" && echo base >f && "${G[@]}" add f && "${G[@]}" commit -qm base && "${G[@]}" push -q origin HEAD:develop \
    && "${G[@]}" checkout -qb side && echo side >f && "${G[@]}" commit -qam side && "${G[@]}" push -q origin side \
    && "${G[@]}" checkout -q develop && echo other >f && "${G[@]}" commit -qam other && "${G[@]}" push -q origin develop )
}

echo "adapter: leftovers in the adapter's own worktree are saved and cleaned"
mq_setup; conflict_repo
printf 'COPY_FILES="local.properties"\n' >>"$FAKE_DIR/profiles/mq-test.env"
echo key=1 >"$FAKE_DIR/main/local.properties"   # not ignored: only COPY_FILES keeps it out of the check
export REPO_DIR="$FAKE_DIR/main"; unset MQ_WORKTREE WORKTREE
OLD_HOME="$HOME"; export HOME="$FAKE_DIR/home"
own_wt="$HOME/.cache/mq/worktrees/mq-test"
stop_event "STOP 31: CI failing" "31"
expect "the first event creates the default worktree and runs" "$(claude_calls) $(cat "$own_wt/f" 2>/dev/null)" "1 other"
stop_event "STOP 31: CI failing" "31"
expect "a copied COPY_FILES file is not a leftover" "$(grep -c '^RECOVERED' "$STATE_DIR/state.md")" "0"
echo dirty >"$own_wt/f"; echo precious >"$own_wt/new.txt"; mkdir -p "$own_wt/sub"; echo deep >"$own_wt/sub/n.txt"
stop_event "STOP 31: CI failing" "31"
expect "the next event still starts its run" "$(claude_calls)" "3"
expect "on a clean worktree" "$(git -C "$own_wt" status --porcelain --untracked-files=all -- . ':(exclude)local.properties')" ""
expect "with the copied file still there" "$(cat "$own_wt/local.properties" 2>/dev/null)" "key=1"
saved="$(find "$STATE_DIR/interrupted" -name diff.patch 2>/dev/null | head -1)"
expect_has "the edit is saved under the state" "$(cat "$saved" 2>/dev/null)" "+dirty"
expect "and the untracked files' contents" "$(cat "$(dirname "$saved")/untracked-files/new.txt" "$(dirname "$saved")/untracked-files/sub/n.txt" 2>/dev/null | tr '\n' ' ')" "precious deep "
expect_has "and state.md says so, without blocking" "$(cat "$STATE_DIR/state.md")" "RECOVERED: $own_wt held uncommitted changes"
expect "nothing BLOCKED" "$(grep -c '^BLOCKED' "$STATE_DIR/state.md")" "0"
export HOME="$OLD_HOME"; unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: an ignored file the reset or the checkout would overwrite is kept"
mq_setup; conflict_repo
export REPO_DIR="$FAKE_DIR/main"; unset MQ_WORKTREE WORKTREE
OLD_HOME="$HOME"; export HOME="$FAKE_DIR/home"
own_wt="$HOME/.cache/mq/worktrees/mq-test"
stop_event "STOP 33: CI failing" "33"
excl="$(git -C "$own_wt" rev-parse --path-format=absolute --git-path info/exclude)"; mkdir -p "$(dirname "$excl")"
git -C "$own_wt" rm -q --cached f; echo f >>"$excl"; echo precious-ignored >"$own_wt/f"
expect "the setup: f is deleted in the index and ignored, with new contents" "$(git -C "$own_wt" status --porcelain --ignored -- f | tr '\n' ' ')" "D  f !! f "
stop_event "STOP 33: CI failing" "33"
saved="$(find "$STATE_DIR/interrupted" -name head-paths.list 2>/dev/null | head -1)"
expect "the ignored file at a path HEAD tracks is saved before the reset" "$(cat "$(dirname "$saved")/head-paths/f" 2>/dev/null)" "precious-ignored"
expect "and listed" "$(cat "$saved" 2>/dev/null)" "f"
expect "the reset then put HEAD's copy back, and the run went on" "$(cat "$own_wt/f") $(claude_calls)" "other 2"
: >"$excl"
( cd "$FAKE_DIR/main" && echo theirs >cfg && "${G[@]}" add cfg && "${G[@]}" commit -qm cfg && "${G[@]}" push -q origin develop )
echo cfg >>"$excl"; echo mine >"$own_wt/cfg"
stop_event "STOP 33: CI failing" "33"
expect "an ignored file where the base now tracks one blocks the checkout instead of being overwritten" "$(cat "$own_wt/cfg") $(claude_calls)" "mine 2"
expect_has "and the BLOCKED says why" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "would be overwritten"
export HOME="$OLD_HOME"; unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: an ignored directory or file in the way of a tracked path is kept"
mq_setup; conflict_repo
( cd "$FAKE_DIR/main" && mkdir d && echo x >d/x && "${G[@]}" add d/x && "${G[@]}" commit -qm d && "${G[@]}" push -q origin develop )
export REPO_DIR="$FAKE_DIR/main"; unset MQ_WORKTREE WORKTREE
OLD_HOME="$HOME"; export HOME="$FAKE_DIR/home"
own_wt="$HOME/.cache/mq/worktrees/mq-test"
stop_event "STOP 34: CI failing" "34"
excl="$(git -C "$own_wt" rev-parse --path-format=absolute --git-path info/exclude)"; mkdir -p "$(dirname "$excl")"
# HEAD and the index still track file f and d/x; the working tree has an ignored directory at f
# and an ignored file at d. No index deletion: only the working tree changed.
rm "$own_wt/f"; mkdir "$own_wt/f"; echo important >"$own_wt/f/important"; echo f >>"$excl"
rm -r "$own_wt/d"; echo d-file >"$own_wt/d"; echo d >>"$excl"
expect "the setup: both tracked paths read as deleted, nothing staged" "$(git -C "$own_wt" status --porcelain --untracked-files=all | tr '\n' ' ')" " D d/x  D f "
stop_event "STOP 34: CI failing" "34"
saved="$(find "$STATE_DIR/interrupted" -name head-paths.list 2>/dev/null | head -1)"
expect "an ignored directory at a path HEAD tracks as a file is saved before the reset" "$(cat "$(dirname "$saved")/head-paths/f/important" 2>/dev/null)" "important"
expect "an ignored file at a parent of a path HEAD tracks is saved too" "$(cat "$(dirname "$saved")/head-paths/d" 2>/dev/null)" "d-file"
expect "both are listed" "$(tr '\n' ' ' <"$saved" 2>/dev/null)" "d f "
expect "the reset then put HEAD's copies back, and the run went on" "$(cat "$own_wt/f" "$own_wt/d/x" 2>/dev/null | tr '\n' ' ')$(claude_calls)" "other x 2"
export HOME="$OLD_HOME"; unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: a nested COPY_FILES path is copied, and a copy that fails blocks"
mq_setup; conflict_repo
printf 'COPY_FILES="cfg/local.properties"\n' >>"$FAKE_DIR/profiles/mq-test.env"
mkdir -p "$FAKE_DIR/main/cfg"; echo key=2 >"$FAKE_DIR/main/cfg/local.properties"
export REPO_DIR="$FAKE_DIR/main"; unset MQ_WORKTREE WORKTREE
OLD_HOME="$HOME"; export HOME="$FAKE_DIR/home"
own_wt="$HOME/.cache/mq/worktrees/mq-test"
stop_event "STOP 35: CI failing" "35"
expect "a nested file is copied into a new worktree that lacks its directory, and the run starts" "$(cat "$own_wt/cfg/local.properties" 2>/dev/null) $(claude_calls)" "key=2 1"
stop_event "STOP 35: CI failing" "35"
expect "the copied nested file is no leftover on the next event" "$(grep -c '^RECOVERED' "$STATE_DIR/state.md") $(claude_calls)" "0 2"
chmod 000 "$FAKE_DIR/main/cfg/local.properties"
stop_event "STOP 35: CI failing" "35"
chmod 644 "$FAKE_DIR/main/cfg/local.properties"
expect "a copy that fails starts no run" "$(claude_calls)" "2"
expect_has "and blocks, naming the file" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "copying COPY_FILES cfg/local.properties"
export HOME="$OLD_HOME"; unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: an ignored file that a rebase's abort would write over is saved first"
# The finding's steps: the topic branch changes f, then adds h; the rebase stops on f, before the
# commit that adds h, so HEAD does not track h; an ignored local h exists. The abort goes back to
# the original tip, which tracks h, and writes over it.
mq_setup
G=(git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=develop)
"${G[@]}" init -q --bare "$FAKE_DIR/origin.git"
"${G[@]}" clone -q "$FAKE_DIR/origin.git" "$FAKE_DIR/main" 2>/dev/null
( cd "$FAKE_DIR/main" && echo base >f && "${G[@]}" add f && "${G[@]}" commit -qm base && "${G[@]}" push -q origin HEAD:develop \
  && "${G[@]}" checkout -qb topic && echo side >f && "${G[@]}" commit -qam side && echo tracked-h >h && "${G[@]}" add h \
  && "${G[@]}" commit -qm h && "${G[@]}" push -q origin topic \
  && "${G[@]}" checkout -q develop && echo other >f && "${G[@]}" commit -qam other && "${G[@]}" push -q origin develop )
export REPO_DIR="$FAKE_DIR/main" MQ_WORKTREE="$FAKE_DIR/rebase-wt"
"${G[@]}" -C "$REPO_DIR" worktree add -q --detach "$MQ_WORKTREE" origin/topic
"${G[@]}" -C "$MQ_WORKTREE" rebase origin/develop >/dev/null 2>&1   # stops on f
rm_dir="$("${G[@]}" -C "$MQ_WORKTREE" rev-parse --path-format=absolute --git-path rebase-merge)"
excl="$("${G[@]}" -C "$MQ_WORKTREE" rev-parse --path-format=absolute --git-path info/exclude)"; mkdir -p "$(dirname "$excl")"
echo h >>"$excl"; echo precious >"$MQ_WORKTREE/h"
expect "the setup: a rebase stopped before h, with an ignored h" "$([ -d "$rm_dir" ] && echo rebasing) $("${G[@]}" -C "$MQ_WORKTREE" ls-files h)|$("${G[@]}" -C "$MQ_WORKTREE" status --porcelain --ignored -- h)" "rebasing |!! h"
orig="$(cat "$rm_dir/orig-head")"; echo nonsense >"$rm_dir/orig-head"
stop_event "STOP 36: merge conflict with base" "36"
expect "a rebase whose original tip cannot be read starts no run" "$(claude_calls)" "0"
expect_has "and blocks before any abort" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "rebase-merge/orig-head names no commit"
expect "with the rebase and h as they were" "$([ -d "$rm_dir" ] && echo rebasing) $(cat "$MQ_WORKTREE/h")" "rebasing precious"
echo "$orig" >"$rm_dir/orig-head"
stop_event "STOP 36: merge conflict with base" "36"
saved="$(find "$STATE_DIR/interrupted" -name head-paths.list 2>/dev/null | head -1)"
expect "the ignored h is saved before the abort writes the original tip's h over it" "$(cat "$(dirname "$saved")/head-paths/h" 2>/dev/null)" "precious"
expect_has "and listed" "$(cat "$saved" 2>/dev/null)" "h"
expect "the rebase was aborted and the run went on" "$([ -d "$rm_dir" ] && echo rebasing || echo clean) $(claude_calls)" "clean 1"
expect "nothing else BLOCKED" "$(grep -c '^BLOCKED' "$STATE_DIR/state.md")" "1"
unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: an abort that fails blocks before any reset"
mq_setup; conflict_repo
export REPO_DIR="$FAKE_DIR/main" MQ_WORKTREE="$FAKE_DIR/abort-wt"
"${G[@]}" -C "$REPO_DIR" worktree add -q --detach "$MQ_WORKTREE" origin/side
"${G[@]}" -C "$MQ_WORKTREE" merge -q origin/develop >/dev/null 2>&1
real_git="$(command -v git)"
printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = --abort ] && { echo "error: simulated abort refusal" >&2; exit 128; }; done\nexec %q "$@"\n' "$real_git" >"$FAKE_DIR/bin/git"
chmod +x "$FAKE_DIR/bin/git"
stop_event "STOP 32: merge conflict with base" "32"
rm -f "$FAKE_DIR/bin/git"   # later setups keep this directory on PATH
expect "a failed abort starts no run" "$(claude_calls)" "0"
expect_has "and blocks with the abort's error" "$(grep '^BLOCKED' "$STATE_DIR/state.md")" "simulated abort refusal"
expect "the merge is still in progress" "$(test -e "$("${G[@]}" -C "$MQ_WORKTREE" rev-parse --path-format=absolute --git-path MERGE_HEAD)" && echo merging || echo gone)" "merging"
expect_has "with its conflict markers in place (no reset)" "$(cat "$MQ_WORKTREE/f")" "<<<<<<<"
saved="$(find "$STATE_DIR/interrupted" -name diff.patch 2>/dev/null | head -1)"
expect_has "the backup is kept" "$(cat "$saved" 2>/dev/null)" "+<<<<<<<"
expect_has "and the abort's stderr" "$(cat "$(dirname "$saved")/abort.err" 2>/dev/null)" "simulated abort refusal"
unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: a staged change left in the index by an unfinished merge is saved too"
mq_setup
G=(git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=develop)
"${G[@]}" init -q --bare "$FAKE_DIR/origin.git"
"${G[@]}" clone -q "$FAKE_DIR/origin.git" "$FAKE_DIR/main" 2>/dev/null
( cd "$FAKE_DIR/main" && echo base >f && echo base >h && "${G[@]}" add f h && "${G[@]}" commit -qm base && "${G[@]}" push -q origin HEAD:develop \
  && "${G[@]}" checkout -qb side && echo side >f && "${G[@]}" commit -qam side && "${G[@]}" push -q origin side \
  && "${G[@]}" checkout -q develop && echo other >f && "${G[@]}" commit -qam other && "${G[@]}" push -q origin develop )
export REPO_DIR="$FAKE_DIR/main" MQ_WORKTREE="$FAKE_DIR/staged-wt"
"${G[@]}" -C "$REPO_DIR" worktree add -q --detach "$MQ_WORKTREE" origin/side
"${G[@]}" -C "$MQ_WORKTREE" merge -q origin/develop >/dev/null 2>&1   # conflicts on f only
echo staged >"$MQ_WORKTREE/h"; "${G[@]}" -C "$MQ_WORKTREE" add h      # a staged change to h
"${G[@]}" -C "$MQ_WORKTREE" show HEAD:h >"$MQ_WORKTREE/h"             # then the file put back to HEAD
expect "the staged change is in the index only" "$("${G[@]}" -C "$MQ_WORKTREE" diff --cached --name-only -- h)" "h"
expect "and the working file of h is at HEAD" "$("${G[@]}" -C "$MQ_WORKTREE" diff --name-only HEAD -- h)" ""
stop_event "STOP 29: merge conflict with base" "29"
saved_idx="$(find "$STATE_DIR/interrupted" -name index.patch 2>/dev/null | head -1)"
expect_has "the staged change is saved in index.patch" "$(cat "$saved_idx" 2>/dev/null)" "+staged"
expect_has "next to the diff against HEAD" "$(cat "$(dirname "$saved_idx")/diff.patch" 2>/dev/null)" "+<<<<<<<"
# git merge --abort refuses an index entry that differs from both HEAD and the working file.
expect "the abort git refused starts no run" "$(claude_calls)" "0"
expect_has "and blocks, naming the abort" "$(grep '^BLOCKED' "$STATE_DIR/state.md")" "aborting MERGE_HEAD failed"
expect "with the index left as it was (no reset)" "$("${G[@]}" -C "$MQ_WORKTREE" diff --cached --name-only -- h)" "h"
unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"

echo "adapter: worktree recovery, row by row (docs/adr/0002 \"Worktree recovery\")"
# recovery_repo: origin/develop changes f and adds a/b; side changes f; topic changes f, then adds
# a file a (where develop has a directory) and h. g is never touched, for an autostash.
recovery_repo() {
  G=(git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c init.defaultBranch=develop)
  "${G[@]}" init -q --bare "$FAKE_DIR/origin.git"
  "${G[@]}" clone -q "$FAKE_DIR/origin.git" "$FAKE_DIR/main" 2>/dev/null
  ( cd "$FAKE_DIR/main" && echo base >f && echo g >g && "${G[@]}" add f g && "${G[@]}" commit -qm base \
    && "${G[@]}" push -q origin HEAD:develop \
    && "${G[@]}" checkout -qb side && echo side >f && "${G[@]}" commit -qam side && "${G[@]}" push -q origin side \
    && "${G[@]}" checkout -q develop && "${G[@]}" checkout -qb topic && echo side >f && "${G[@]}" commit -qam side \
    && echo file-a >a && echo tracked-h >h && "${G[@]}" add a h && "${G[@]}" commit -qm a && "${G[@]}" push -q origin topic \
    && "${G[@]}" checkout -q develop && echo other >f && mkdir a && echo x >a/b && "${G[@]}" add f a/b \
    && "${G[@]}" commit -qm other && "${G[@]}" push -q origin develop )
}
# a person's worktree at REF, in W
person_wt() { W="$FAKE_DIR/rwt"; export MQ_WORKTREE="$W"; "${G[@]}" -C "$REPO_DIR" worktree add -q --detach "$W" "$1"; }
git_path() { "${G[@]}" -C "$W" rev-parse --path-format=absolute --git-path "$1"; }
exclude() { local e; e="$(git_path info/exclude)"; mkdir -p "$(dirname "$e")"; printf '%s\n' "$@" >>"$e"; }
in_progress() { [ -e "$(git_path "$1")" ] && echo yes || echo no; }
saved() { cat "$SAVED/$1" 2>/dev/null; }

setup_clean() { person_wt origin/side; }
check_clean() { expect_none "clean: nothing saved" "$STATE_DIR/interrupted"; }

setup_edits_person() { person_wt origin/side; echo dirty >"$W/f"; echo mine >"$W/n.txt"; }
check_edits_person() {
  expect "edits_person: the edits are untouched" "$(cat "$W/f" "$W/n.txt" | tr '\n' ' ')" "dirty mine "
  expect_none "edits_person: nothing saved" "$STATE_DIR/interrupted"
}

setup_edits_own() { echo dirty >"$W/f"; echo new >"$W/n.txt"; }
check_edits_own() {
  expect_has "edits_own: the edit is saved" "$(saved diff.patch)" "+dirty"
  expect "edits_own: and the untracked file's contents" "$(saved untracked-files/n.txt)" "new"
  expect "edits_own: the worktree is clean" "$(git -C "$W" status --porcelain --untracked-files=all)" ""
}

setup_ignored_own() { rm "$W/f"; mkdir "$W/f"; echo important >"$W/f/important"; exclude f; }
check_ignored_own() {
  expect "ignored_own: the ignored directory at a tracked path is saved" "$(saved head-paths/f/important)" "important"
  expect "ignored_own: HEAD's f is back" "$(cat "$W/f" 2>/dev/null)" "other"
}

setup_merge_untracked_person() { person_wt origin/side; "${G[@]}" -C "$W" merge -q origin/develop >/dev/null 2>&1; echo keep >"$W/u.txt"; }
check_merge_untracked_person() {
  expect "merge_untracked_person: the merge is untouched" "$(in_progress MERGE_HEAD) $(cat "$W/u.txt")" "yes keep"
  expect_has "merge_untracked_person: with its conflict markers" "$(cat "$W/f")" "<<<<<<<"
  expect_none "merge_untracked_person: nothing saved" "$STATE_DIR/interrupted"
}

setup_unreadable_target() {
  person_wt origin/topic; "${G[@]}" -C "$W" rebase origin/develop >/dev/null 2>&1
  echo nonsense >"$(git_path rebase-merge)/orig-head"
}
check_unreadable_target() {
  expect "unreadable_target: the rebase is untouched" "$(in_progress rebase-merge)" "yes"
  expect_none "unreadable_target: nothing saved" "$STATE_DIR/interrupted"
}

setup_merge() { person_wt origin/side; "${G[@]}" -C "$W" merge -q origin/develop >/dev/null 2>&1; }
check_merge() {
  expect "merge: aborted" "$(in_progress MERGE_HEAD)" "no"
  expect_has "merge: its diff saved first" "$(saved diff.patch)" "+<<<<<<<"
}

setup_cherry_pick() { person_wt origin/side; "${G[@]}" -C "$W" cherry-pick origin/develop >/dev/null 2>&1; }
check_cherry_pick() {
  expect "cherry_pick: aborted, the run on the base" "$(in_progress CHERRY_PICK_HEAD) $(cat "$W/f")" "no other"
  expect_has "cherry_pick: its diff saved first" "$(saved diff.patch)" "+<<<<<<<"
}

setup_rebase_ignored() {
  person_wt origin/topic; "${G[@]}" -C "$W" rebase origin/develop >/dev/null 2>&1
  exclude h; echo precious >"$W/h"
}
check_rebase_ignored() {
  expect "rebase_ignored: the ignored h the abort writes over is saved" "$(saved head-paths/h)" "precious"
  expect "rebase_ignored: aborted" "$(in_progress rebase-merge)" "no"
}

# HEAD (develop's tip, mid-rebase) tracks the file a/b, the original tip the file a. An ignored
# directory at a/b and an ignored a/sibling: the abort removes the directory a to write the file a.
setup_overlap() {
  person_wt origin/topic; "${G[@]}" -C "$W" rebase origin/develop >/dev/null 2>&1
  rm "$W/a/b"; mkdir "$W/a/b"; echo in-b >"$W/a/b/inner"; echo sib >"$W/a/sibling"; exclude a/b/ a/sibling
}
check_overlap() {
  expect "overlap: the sibling the abort removes is saved, with its contents" "$(saved head-paths/a/sibling)" "sib"
  expect "overlap: and what sat at a/b" "$(saved head-paths/a/b/inner)" "in-b"
  expect "overlap: listed once, as the outer path" "$(saved head-paths.list | tr '\n' ' ')" "a "
  expect "overlap: aborted, and the run on the base" "$(in_progress rebase-merge) $(cat "$W/a/b" 2>/dev/null)" "no x"
}

setup_autostash_merge() {
  person_wt origin/side; echo dirty >>"$W/g"
  "${G[@]}" -C "$W" merge -q --autostash origin/develop >/dev/null 2>&1
}
check_autostash_merge() {
  expect "autostash_merge: the merge and its autostash are untouched" "$(in_progress MERGE_HEAD) $(in_progress MERGE_AUTOSTASH)" "yes yes"
  expect_none "autostash_merge: nothing saved" "$STATE_DIR/interrupted"
  expect "autostash_merge: nothing pushed onto the shared stash list" "$("${G[@]}" -C "$W" stash list | wc -l | tr -d ' ')" "0"
}

setup_autostash_rebase() {
  person_wt origin/topic; echo dirty >>"$W/g"
  "${G[@]}" -C "$W" -c rebase.autoStash=true rebase origin/develop >/dev/null 2>&1
}
check_autostash_rebase() {
  expect "autostash_rebase: the rebase and its autostash are untouched" "$(in_progress rebase-merge) $(in_progress rebase-merge/autostash)" "yes yes"
  expect_none "autostash_rebase: nothing saved" "$STATE_DIR/interrupted"
}

setup_abort_fails() {
  person_wt origin/side; "${G[@]}" -C "$W" merge -q origin/develop >/dev/null 2>&1
  printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = --abort ] && { echo "error: simulated abort refusal" >&2; exit 128; }; done\nexec %q "$@"\n' \
    "$(command -v git)" >"$FAKE_DIR/bin/git"; chmod +x "$FAKE_DIR/bin/git"
}
check_abort_fails() {
  rm -f "$FAKE_DIR/bin/git"
  expect "abort_fails: the merge is still there" "$(in_progress MERGE_HEAD)" "yes"
  expect_has "abort_fails: not reset" "$(cat "$W/f")" "<<<<<<<"
  expect_has "abort_fails: the save is kept" "$(saved diff.patch)" "+<<<<<<<"
  expect_has "abort_fails: with the abort's stderr" "$(saved abort.err)" "simulated abort refusal"
}

setup_save_fails() {
  person_wt origin/side; "${G[@]}" -C "$W" merge -q origin/develop >/dev/null 2>&1
  : >"$STATE_DIR/interrupted"   # a file where the save directory goes
}
# save-fails expects a mkdir error on stderr; every row asserts on state.md and the worktree instead
stop_event_quiet() { stop_event "$@" 2>/dev/null; }
check_save_fails() {
  expect "save_fails: the merge is still there, not reset" "$(in_progress MERGE_HEAD) $(grep -c '<<<<<<<' "$W/f")" "yes 1"
  rm -f "$STATE_DIR/interrupted"
}

# branch_from_develop NAME CMD…: in the main clone, a branch NAME off origin/develop where CMD ran
# (in that clone) and was committed, pushed; the clone goes back to develop. Then W fetches it.
branch_from_develop() {
  local name="$1"; shift
  ( cd "$FAKE_DIR/main" && "${G[@]}" checkout -qb "$name" origin/develop && "$@" && "${G[@]}" commit -qm "$name" \
    && "${G[@]}" push -q origin "$name" && "${G[@]}" checkout -q develop ) >/dev/null 2>&1
  "${G[@]}" -C "$W" fetch -q origin
}

# A populated submodule with an edit, and submodule.recurse=true: a reset would discard the edit.
add_submodule() { "${G[@]}" -c protocol.file.allow=always submodule add -q "$FAKE_DIR/subrepo" sm; }
setup_submodule_own() {
  "${G[@]}" init -q "$FAKE_DIR/subrepo"; ( cd "$FAKE_DIR/subrepo" && echo s >s && "${G[@]}" add s && "${G[@]}" commit -qm s )
  branch_from_develop withsub add_submodule
  "${G[@]}" -C "$W" checkout -q --detach origin/withsub
  "${G[@]}" -C "$W" -c protocol.file.allow=always submodule update -q --init 2>/dev/null
  echo edited >"$W/sm/s"; "${G[@]}" -C "$W" config submodule.recurse true
}
check_submodule_own() {
  expect "submodule_own: the edit inside the submodule is untouched" "$(cat "$W/sm/s")" "edited"
  expect_none "submodule_own: nothing saved, nothing reset" "$STATE_DIR/interrupted"
  "${G[@]}" -C "$W" config --unset submodule.recurse
}

# A rebuild committed on a detached HEAD and not pushed, in an otherwise clean worktree.
setup_detached_tip_own() {
  echo t >"$W/t"; "${G[@]}" -C "$W" add t; "${G[@]}" -C "$W" commit -qm unpushed
  KEPT_SHA="$("${G[@]}" -C "$W" rev-parse HEAD)"
}
check_detached_tip_own() {
  expect "detached_tip_own: the unpublished commit is kept under refs/mq/kept/" \
    "$("${G[@]}" -C "$W" for-each-ref --format='%(objectname)' refs/mq/kept/)" "$KEPT_SHA"
  expect_has "detached_tip_own: and state.md names it" "$(grep '^KEPT:' "$STATE_DIR/state.md")" "$KEPT_SHA"
  expect "detached_tip_own: the run then goes on, on the base" "$(cat "$W/f")" "other"
}

# A tracked file whose name ends in a newline, replaced by an ignored directory, beside an
# unrelated untracked file with the name minus the newline.
NL=$'n\n'
add_nl() { printf x >"$NL" && "${G[@]}" add -- "$NL"; }
setup_newline_path_own() {
  branch_from_develop nl add_nl
  "${G[@]}" -C "$W" checkout -q --detach origin/nl
  rm "$W/$NL"; mkdir "$W/$NL"; echo precious >"$W/$NL/keep"; exclude 'n?'; echo unrelated >"$W/n"
}
check_newline_path_own() {
  expect "newline_path_own: the ignored directory at the newline-named path is saved" "$(cat "$SAVED/head-paths/$NL/keep" 2>/dev/null)" "precious"
  expect "newline_path_own: and the unrelated file is saved as itself, not in its place" \
    "$(cat "$SAVED/untracked-files/n" 2>/dev/null) $([ -e "$SAVED/head-paths/n" ] && echo wrong || echo right)" "unrelated right"
}

# A diff driver that prints a summary and exits 0, over a worktree-only edit of f and a staged
# edit of g whose working file is back at HEAD: the patches must hold the edits, not the summary.
driver_edits() {
  printf '#!/bin/bash\necho "driver summary only"\n' >"$FAKE_DIR/summary-driver"; chmod +x "$FAKE_DIR/summary-driver"
  echo dirty >"$W/f"; echo staged-g >"$W/g"; "${G[@]}" -C "$W" add g; "${G[@]}" -C "$W" show HEAD:g >"$W/g"
}
check_driver_edits() {
  expect_has "$1: the worktree edit is in diff.patch" "$(saved diff.patch)" "+dirty"
  expect_has "$1: the staged edit is in index.patch" "$(saved index.patch)" "+staged-g"
  expect "$1: no driver output in either" "$(cat "$SAVED/diff.patch" "$SAVED/index.patch" 2>/dev/null | grep -c 'driver summary')" "0"
  expect "$1: the worktree is clean" "$(git -C "$W" status --porcelain --untracked-files=all)" ""
}
setup_diff_external_own() { driver_edits; "${G[@]}" -C "$W" config diff.external "$FAKE_DIR/summary-driver"; }
check_diff_external_own() { check_driver_edits diff_external_own; "${G[@]}" -C "$W" config --unset diff.external; }
# The textconv is set through info/attributes, which is no untracked file for the save to pick up.
setup_diff_textconv_own() {
  driver_edits; "${G[@]}" -C "$W" config diff.summary.textconv "$FAKE_DIR/summary-driver"
  local a; a="$(git_path info/attributes)"; mkdir -p "$(dirname "$a")"; printf 'f diff=summary\ng diff=summary\n' >"$a"
}
check_diff_textconv_own() {
  check_driver_edits diff_textconv_own
  "${G[@]}" -C "$W" config --unset diff.summary.textconv; rm -f "$(git_path info/attributes)"
}

# name | worktree | runs | BLOCKED says (- for no BLOCKED); in the ADR's order
RECOVERY_ROWS=(
  "autostash_merge|person|0|MERGE_AUTOSTASH"
  "autostash_rebase|person|0|rebase-merge/autostash"
  "submodule_own|own|0|submodule with changes"
  "detached_tip_own|own|1|-"
  "clean|person|1|-"
  "edits_person|person|0|not the adapter's own worktree"
  "edits_own|own|1|-"
  "diff_external_own|own|1|-"
  "diff_textconv_own|own|1|-"
  "ignored_own|own|1|-"
  "newline_path_own|own|1|-"
  "merge_untracked_person|person|0|and untracked files"
  "unreadable_target|person|0|rebase-merge/orig-head names no commit"
  "merge|person|1|-"
  "cherry_pick|person|1|-"
  "rebase_ignored|person|1|-"
  "overlap|person|1|-"
  "save_fails|person|0|could not be saved"
  "abort_fails|person|0|simulated abort refusal"
)
for row in "${RECOVERY_ROWS[@]}"; do
  IFS='|' read -r name kind runs says <<<"$row"
  mq_setup; recovery_repo
  export REPO_DIR="$FAKE_DIR/main"; unset MQ_WORKTREE WORKTREE; OLD_HOME="$HOME"
  before=0
  if [ "$kind" = own ]; then
    export HOME="$FAKE_DIR/home"; W="$HOME/.cache/mq/worktrees/mq-test"
    stop_event "STOP 40: CI failing" "40"; before="$(claude_calls)"
  fi
  "setup_$name"
  stop_event_quiet "STOP 41: CI failing" "41"
  expect "$name: runs" "$(($(claude_calls) - before))" "$runs"
  if [ "$says" = - ]; then expect "$name: nothing BLOCKED" "$(grep -c '^BLOCKED' "$STATE_DIR/state.md")" "0"
  else expect_has "$name: BLOCKED says why" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "$says"; fi
  SAVED="$(find "$STATE_DIR/interrupted" -name status 2>/dev/null | head -1)"; SAVED="${SAVED%/status}"; SAVED="${SAVED:-/nonexistent}"
  "check_$name"
  export HOME="$OLD_HOME"; unset REPO_DIR; export MQ_WORKTREE="$FAKE_DIR/wt"
done

echo "adapter: claude must be new enough to keep ambient settings out"
mq_setup; export FAKE_CLAUDE_VERSION=2.1.200
stop_event "STOP 26: CI failing"
expect "an older claude starts no run" "$(claude_calls)" "0"
expect_has "and blocks with the version it needs" "$(cat "$STATE_DIR/state.md")" "older than 2.1.314"
unset FAKE_CLAUDE_VERSION

echo "adapter: a run past its timeout is killed and blocks"
mq_setup; export FAKE_CLAUDE_OUTCOME=sleep MQ_RUN_TIMEOUT=1
start=$SECONDS; stop_event "STOP 40: CI failing"; elapsed=$((SECONDS - start))
expect "the timeout is enforced (run returns within 10 s)" "$([ "$elapsed" -lt 10 ] && echo yes || echo no)" "yes"
expect_has "runs.log says timeout" "$(cat "$STATE_DIR/runs.log")" "outcome=timeout"
expect_has "and state.md says it blocked" "$(cat "$STATE_DIR/state.md")" "ran past 1s"
mq_setup; export FAKE_CLAUDE_OUTCOME=ignore-term MQ_RUN_TIMEOUT=1 MQ_KILL_GRACE=1
start=$SECONDS; stop_event "STOP 41: CI failing"; elapsed=$((SECONDS - start))
expect "a run that ignores SIGTERM is killed after the grace (returns within 10 s)" "$([ "$elapsed" -lt 10 ] && echo yes || echo no)" "yes"
expect_has "and still counts as a timeout, not an error" "$(cat "$STATE_DIR/runs.log")" "pr=41 model=haiku attempt=1 outcome=timeout"
expect_none "and the lock is released" "$STATE_DIR/run.lock"
mq_setup; export FAKE_CLAUDE_OUTCOME=spawn-child MQ_RUN_TIMEOUT=1
stop_event "STOP 42: CI failing"; sleep 0.5
expect "the run's child recorded its pid" "$(grep -cE '^[0-9]+$' "$FAKE_DIR/child-pid" 2>/dev/null)" "1"
expect "a child the run started is stopped with it" "$(kill -0 "$(cat "$FAKE_DIR/child-pid")" 2>/dev/null && echo alive || echo gone)" "gone"
mq_setup; export FAKE_CLAUDE_OUTCOME=killed MQ_RUN_TIMEOUT=20
stop_event "STOP 43: CI failing"
expect_has "a run KILLed from outside, before its deadline, is an error, not a timeout" "$(cat "$STATE_DIR/runs.log")" "pr=43 model=haiku attempt=1 outcome=error"
expect_has "and says the exit it saw" "$(cat "$STATE_DIR/state.md")" "failed (exit 137)"
export FAKE_CLAUDE_OUTCOME=ok MQ_RUN_TIMEOUT=20 MQ_KILL_GRACE=2

echo "mqlib: the timeout fallback (no timeout/gtimeout)"
mq_setup
start=$SECONDS
MQ_KILL_GRACE=1 bash -c '. "$1"; _timeout_fallback 1 bash -c "sleep 30 & echo \$! >\"$2/fb-child\"; sleep 30"' _ "$LIB" "$FAKE_DIR"; rc=$?
expect "it returns 124 on timeout" "$rc" "124"
sleep 0.3
expect "the command's child recorded its pid" "$(grep -cE '^[0-9]+$' "$FAKE_DIR/fb-child" 2>/dev/null)" "1"
expect "and the command's children go with it (the whole process group)" "$(kill -0 "$(cat "$FAKE_DIR/fb-child")" 2>/dev/null && echo alive || echo gone)" "gone"
MQ_KILL_GRACE=1 bash -c '. "$1"; _timeout_fallback 1 bash -c "trap \"\" TERM; sleep 30"' _ "$LIB"; rc=$?
expect "a command that ignores SIGTERM gets KILL after the grace" "$rc" "124"
expect "within seconds, not the command's 30" "$([ $((SECONDS - start)) -lt 10 ] && echo yes || echo no)" "yes"
bash -c '. "$1"; _timeout_fallback 5 bash -c "exit 7"' _ "$LIB"; rc=$?
expect "a command that ends in time keeps its own exit code" "$rc" "7"

echo "mqlib: run_with_timeout supervises the whole group"
mq_setup
# The leader exits on TERM at once; its child ignores TERM. Only the KILL after the grace ends it.
start=$SECONDS
MQ_KILL_GRACE=1 bash -c '. "$1"; run_with_timeout 1 bash -c "(trap \"\" TERM; sleep 30; :) & echo \$! >\"$2/rt-child\"; sleep 30"' _ "$LIB" "$FAKE_DIR"; rc=$?
expect "a timed-out command whose child ignores TERM returns 124" "$rc" "124"
expect "the child recorded its pid" "$(grep -cE '^[0-9]+$' "$FAKE_DIR/rt-child")" "1"
expect "and only once that child is gone (no sleep before this check)" "$(kill -0 "$(cat "$FAKE_DIR/rt-child")" 2>/dev/null && echo alive || echo gone)" "gone"
expect "within the deadline plus the grace, not the child's 30 s" "$([ $((SECONDS - start)) -lt 10 ] && echo yes || echo no)" "yes"
MQ_KILL_GRACE=1 bash -c '. "$1"; run_with_timeout 20 bash -c "(trap \"\" TERM; sleep 30; :) & echo \$! >\"$2/rt-orphan\"; exit 5"' _ "$LIB" "$FAKE_DIR"; rc=$?
expect "a command that ends in time keeps its status" "$rc" "5"
expect "the orphan recorded its pid" "$(grep -cE '^[0-9]+$' "$FAKE_DIR/rt-orphan")" "1"
expect "and what it left running in its group is gone when it returns" "$(kill -0 "$(cat "$FAKE_DIR/rt-orphan")" 2>/dev/null && echo alive || echo gone)" "gone"
start=$SECONDS
bash -c '. "$1"; run_with_timeout 30 bash -c "exit 137"' _ "$LIB"; rc=$?
expect "a 137 before the deadline stays 137 (not a timeout)" "$rc" "137"
expect "and returns at once" "$([ $((SECONDS - start)) -lt 5 ] && echo yes || echo no)" "yes"

echo "adapter: one run per profile"
mq_setup
sleep 60 & live=$!
ln -s "$live:held" "$STATE_DIR/run.lock"
LOCK_WAIT=1 "$ADAPTER" mq-test "STOP 50: CI failing" </dev/null >/dev/null 2>&1; rc=$?
expect "a held lock makes the second event wait, then skip (75)" "$rc" "75"
expect_has "and the skip is logged" "$(cat "$STATE_DIR/runs.log")" "outcome=skipped-locked"
expect_has "and the person is told, since nothing else would tell them" "$(cat "$STATE_DIR/notify.log")" "was not handled (STOP 50: CI failing)"
expect "no claude run started under a held lock" "$(claude_calls)" "0"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
rm -f "$STATE_DIR/run.lock"

mq_setup
ln -s "999999:gone" "$STATE_DIR/run.lock"
stop_event "STOP 51: CI failing"
expect "a lock whose owner is gone is stale and taken" "$(claude_calls)" "1"
expect_none "and released after the run" "$STATE_DIR/run.lock"

# lstart_token PID: the start time as a lock token carries it
lstart_token() { LC_ALL=C ps -o lstart= -p "$1" | tr -s ' ' | sed 's/^ //; s/ $//' | tr ' ' _; }
mq_setup
sleep 60 & live=$!
ln -s "$live:reused@Sat_Jan_1_00:00:00_2000" "$STATE_DIR/run.lock"
stop_event "STOP 54: CI failing"
expect "a lock whose pid now belongs to another process (another start time) is stale and taken" "$(claude_calls)" "1"
expect "and that process is never signalled" "$(kill -0 "$live" 2>/dev/null && echo alive || echo gone)" "alive"
ln -s "$live:same@$(lstart_token "$live")" "$STATE_DIR/run.lock"
LOCK_WAIT=1 "$ADAPTER" mq-test "STOP 55: CI failing" </dev/null >/dev/null 2>&1; rc=$?
expect "a lock whose owner has the recorded start time is held (skip, 75)" "$rc:$(claude_calls)" "75:1"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null; rm -f "$STATE_DIR/run.lock"

echo "adapter: two events never run at once"
mq_setup; export FAKE_CLAUDE_SLEEP=1
"$ADAPTER" mq-test "manual" </dev/null & a=$!
"$ADAPTER" mq-test "manual" </dev/null & b=$!
wait "$a" "$b"
expect "the two runs did not overlap (start, end, start, end)" "$(tr '\n' ' ' <"$FAKE_DIR/overlap.log")" "start end start end "
unset FAKE_CLAUDE_SLEEP

echo "adapter: a KILLed adapter's agent keeps the lock (paired probe)"
mq_setup; export FAKE_CLAUDE_SLEEP=3
"$ADAPTER" mq-test manual </dev/null & a=$!
wait_for "$FAKE_DIR/overlap.log" "start" >/dev/null
expect "the agent recorded its group against the lock before it ran" "$(cut -d' ' -f1 "$STATE_DIR/run.agent" 2>/dev/null)" "$(readlink "$STATE_DIR/run.lock")"
kill -KILL "$a"; wait "$a" 2>/dev/null   # the adapter only: no EXIT trap, its agent lives on
"$ADAPTER" mq-test manual </dev/null
expect "the next event waits for the orphaned agent instead of starting a second one" "$(tr '\n' ' ' <"$FAKE_DIR/overlap.log")" "start end start end "
expect_none "and the agent record is gone once both are done" "$STATE_DIR/run.agent"
expect_none "with the lock" "$STATE_DIR/run.lock"
unset FAKE_CLAUDE_SLEEP

echo "adapter: a run interrupted while its agent lives on keeps the lock (paired probe)"
mq_setup; export FAKE_CLAUDE_SLEEP=3
"$ADAPTER" mq-test manual </dev/null & a=$!
wait_for "$FAKE_DIR/overlap.log" "start" >/dev/null
lead="$(cut -d' ' -f2 "$STATE_DIR/run.agent")"
kill -KILL "$(ps -o ppid= -p "$lead" | tr -d ' ')"   # only the subshell running run_with_timeout
wait "$a"
expect "the adapter finished while its agent lives on" "$(kill -0 -- "-$lead" 2>/dev/null && echo alive || echo gone)" "alive"
expect "the agent record stays" "$(cut -d' ' -f2 "$STATE_DIR/run.agent" 2>/dev/null)" "$lead"
expect "and so does the lock, past the adapter's exit" "$(readlink "$STATE_DIR/run.lock" | cut -d: -f1)" "$a"
expect_has "the event is BLOCKED as interrupted" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "while its agent kept running"
"$ADAPTER" mq-test manual </dev/null
expect "the next event waits for that agent instead of starting a second one" "$(tr '\n' ' ' <"$FAKE_DIR/overlap.log")" "start end start end "
expect_none "and the record is gone once both are done" "$STATE_DIR/run.agent"
expect_none "with the lock" "$STATE_DIR/run.lock"
unset FAKE_CLAUDE_SLEEP

mq_setup
set -m; sleep 60 & other=$!; set +m   # a group leader, as the agent's is
ln -s "999999:gone" "$STATE_DIR/run.lock"
printf '999999:gone %s Sat Jan 1 00:00:00 2000\n' "$other" >"$STATE_DIR/run.agent"
stop_event "STOP 52: CI failing"
expect "an agent record whose pid now has another start time holds nothing" "$(claude_calls)" "1"
expect "and that process is never signalled" "$(kill -0 "$other" 2>/dev/null && echo alive || echo gone)" "alive"
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null

mq_setup
set -m; bash -c 'sleep 30 & echo $! >"$1/leaderless-child"; exit 0' _ "$FAKE_DIR" & lead=$!; set +m
wait "$lead" 2>/dev/null; wait_for "$FAKE_DIR/leaderless-child" "" >/dev/null; child="$(cat "$FAKE_DIR/leaderless-child")"
ln -s "999999:gone" "$STATE_DIR/run.lock"
printf '999999:gone %s whenever\n' "$lead" >"$STATE_DIR/run.agent"
LOCK_WAIT=1 "$ADAPTER" mq-test "STOP 53: CI failing" </dev/null >/dev/null 2>&1; rc=$?
expect "an agent group whose leader is gone cannot be verified, so the lock stays held (skip, 75)" "$rc:$(claude_calls)" "75:0"
expect "and nothing signals that group" "$(kill -0 "$child" 2>/dev/null && echo alive || echo gone)" "alive"
kill "$child" 2>/dev/null; rm -f "$STATE_DIR/run.lock" "$STATE_DIR/run.agent"

mq_setup
bash -c '. "$1"; load_profile mq-test; LOCK_TOKEN=999999:gone AGENT_RECORD="$AGENT_REC" _timeout_fallback 5 touch "$2/ran"' _ "$LIB" "$FAKE_DIR"; rc=$?
expect "an agent whose adapter died before its record landed does not start" "$rc" "70"
expect_none "it never ran" "$FAKE_DIR/ran"
expect_none "and leaves no record behind" "$STATE_DIR/run.agent"

echo "mqlib: release keeps the lock and the record while the agent's group lives"
mq_setup
bash -c '. "$1"; load_profile mq-test; take_lock; AGENT_RECORD="$AGENT_REC"
  _timeout_fallback 20 sleep 3 >/dev/null 2>&1 &
  for _ in $(seq 1 50); do [ -s "$AGENT_REC" ] && break; sleep 0.1; done
  release_lock; echo "release=$?"' _ "$LIB" >"$FAKE_DIR/rel"
expect "release refuses while the agent's group lives" "$(cat "$FAKE_DIR/rel")" "release=1"
expect "the lock stays" "$([ -L "$STATE_DIR/run.lock" ] && echo held || echo gone)" "held"
expect "the record names its token" "$(cut -d' ' -f1 "$STATE_DIR/run.agent" 2>/dev/null)" "$(readlink "$STATE_DIR/run.lock")"
LOCK_WAIT=1 holder X 0
expect "a contender cannot take it while that group lives, though its owner is gone" "$(cat "$FAKE_DIR/lock.log")" "nolock X"
LOCK_WAIT=10 holder Y 0
expect "once the group is gone the lock is stale and taken" "$(tail -2 "$FAKE_DIR/lock.log" | tr '\n' ' ')" "start Y end Y "
expect_none "and the record went with it" "$STATE_DIR/run.agent"

echo "mqlib: the lock (docs/adr/0002)"
mq_setup
ln -s "999999:gone" "$STATE_DIR/run.lock"
# B sees the dead owner first and is held between seeing it and breaking it; A breaks it, takes
# the lock and holds it. B must not remove A's lock. Barrier, not sleeps: B is let go only once
# it has seen the dead owner and A holds the replacement.
bar="$FAKE_DIR/barrier"; mkdir "$bar"
MQ_LOCK_BREAK_BARRIER="$bar" holder B 0.5 & b=$!
for _ in $(seq 1 100); do [ -e "$bar/seen" ] && break; sleep 0.1; done
expect "B saw the dead owner and waits at the barrier" "$([ -e "$bar/seen" ] && echo yes || echo no)" "yes"
holder A 2 & a=$!
wait_for "$FAKE_DIR/lock.log" "start A"
expect "A broke the dead lock and holds its own while B waits" "$(tr '\n' ' ' <"$FAKE_DIR/lock.log")" "start A "
touch "$bar/go"
wait "$a" "$b"
expect "two contenders that saw the same dead owner do not both take the lock" "$(tr '\n' ' ' <"$FAKE_DIR/lock.log")" "start A end A start B end B "

mq_setup
bash -c '. "$1"; load_profile mq-test; take_lock; rm -f "$LOCK"; ln -s "$$:someone-else" "$LOCK"; release_lock' _ "$LIB"
expect "release removes only a lock this shell still owns" "$(readlink "$STATE_DIR/run.lock" | cut -d: -f2)" "someone-else"
rm -f "$STATE_DIR/run.lock"

mq_setup
ln -s "999999:gone" "$STATE_DIR/run.lock"; mkdir "$STATE_DIR/run.lock.break"; touch -t 202001010000 "$STATE_DIR/run.lock.break"
LOCK_WAIT=10 holder C 0
expect "a breaker that died inside the break dir does not hold everyone off" "$(cat "$FAKE_DIR/lock.log")" "start C
end C"

mq_setup
bash -c '. "$1"; load_profile mq-test; take_lock; MQ_LOCK_OWNER="$LOCK_TOKEN" LOCK_WAIT=0 bash -c ". \"\$1\"; load_profile mq-test; take_lock && echo nested-ok" _ "$1"; release_lock' _ "$LIB" >"$FAKE_DIR/nested"
expect "a run calling mq does not wait on its own lock" "$(cat "$FAKE_DIR/nested")" "nested-ok"

echo "mq"
mq_setup
out="$("$MQ" start no-such-profile 1 2>&1)"; rc=$?
expect "mq start with no profile refuses (usage, 2)" "$rc" "2"
expect_has "and says where the profile should be" "$out" "no profile"

mq_setup
pr 10 APPROVED develop
out="$(cd / && GH_REPO=other/elsewhere "$MQ" start mq-test base:10 2>&1)"; rc=$?
expect "mq start with a profile starts the queue" "$rc" "0"
qpid="$(sed -n 's/.*queue pid \([0-9]*\).*/\1/p' <<<"$out")"
expect_has "and returns only once the queue has registered under its own pid" "$(cat "$STATE_DIR/last-exit")" "pid=$qpid"
expect "the steps are written" "$(cat "$STATE_DIR/queue.steps")" "base:10"
expect_has "state.md gets the start line" "$(cat "$STATE_DIR/state.md")" "start: base:10"
expect_has "queue.log gets this queue's marker" "$(cat "$STATE_DIR/queue.log")" "--- mq queue "
expect_has "the notify hook names the frozen adapter" "$(cat "$STATE_DIR/notify.cmd")" "adapters/claude/run.sh"
expect_has "and run.path names the frozen copy" "$(cat "$STATE_DIR/run.path")" "$FAKE_DIR/cache/mq-test-"
expect "the queue finishes and its done line runs an agent (haiku)" "$(wait_for "$STATE_DIR/runs.log" "event=done" && echo yes)" "yes"
expect_has "the done run's line is in runs.log" "$(cat "$STATE_DIR/runs.log")" "event=done"
expect "every gh call of the queue went to the profile's repository" "$(sort -u "$FAKE_DIR/gh-repo-env" | tr '\n' ' ')" "o/r "
expect "a run copy was made under the cache, never over an old one" "$(find "$FAKE_DIR/cache" -maxdepth 1 -name 'mq-test-*' | wc -l | tr -d ' ')" "1"

mq_setup
printf 'status=running\npid=%s\nat=2026-12-12T00:00:00Z\n' "$$" >"$STATE_DIR/last-exit"
out="$("$MQ" start mq-test 10 2>&1)"; rc=$?
expect "mq start refuses while a queue runs" "$rc" "1"
expect_has "and says to use mq add" "$out" "use mq add"

echo "mq start: an incomplete run copy starts nothing"
mq_setup; skill_copy; c="$SKILL_COPY"; rm "$c/adapters/claude/run.sh"
out="$("$c/bin/mq" start mq-test 10 2>&1)"; rc=$?
expect "a copy without the adapter fails the start" "$rc" "1"
expect_has "naming what is missing" "$out" "adapters/claude/run.sh missing"
expect "and leaves no run copy behind" "$(find "$FAKE_DIR/cache" -maxdepth 1 -name 'mq-test-*' 2>/dev/null | wc -l | tr -d ' ')" "0"
expect_none "nor publishes its steps" "$STATE_DIR/queue.steps"
expect_none "nor its run path" "$STATE_DIR/run.path"
expect_none "nor a notify hook" "$STATE_DIR/notify.cmd"
expect_has "the record says it stopped, with the steps asked for" "$(cat "$STATE_DIR/last-exit" 2>/dev/null)" "remaining=10"
expect_none "and the lock is released" "$STATE_DIR/run.lock"
mq_setup; skill_copy; c="$SKILL_COPY"; echo x >"$c/zz-unreadable"; chmod 000 "$c/zz-unreadable"
out="$("$c/bin/mq" start mq-test 10 2>&1)"; rc=$?
chmod 644 "$c/zz-unreadable"
expect "a copy that fails partway fails the start" "$rc" "1"
expect_has "and says the copy failed" "$out" "the copy failed"
expect "with no run copy left" "$(find "$FAKE_DIR/cache" -maxdepth 1 -name 'mq-test-*' 2>/dev/null | wc -l | tr -d ' ')" "0"
expect_none "and no steps published" "$STATE_DIR/queue.steps"

echo "mq start: state that cannot be saved starts nothing"
mq_setup; pr 10 APPROVED develop
echo old >"$STATE_DIR/queue.steps"; chmod 444 "$STATE_DIR/queue.steps"
out="$("$MQ" start mq-test 10 2>&1)"; rc=$?
chmod 644 "$STATE_DIR/queue.steps"
expect "a queue.steps that cannot be written fails the start" "$rc" "1"
expect_has "and says the state could not be saved" "$out" "could not be saved"
expect "no queue was started" "$(grep -c '^status=running' "$STATE_DIR/last-exit" 2>/dev/null)" "0"
expect "and no run copy is left" "$(find "$FAKE_DIR/cache" -maxdepth 1 -name 'mq-test-*' 2>/dev/null | wc -l | tr -d ' ')" "0"
expect_none "and the lock is released" "$STATE_DIR/run.lock"

echo "mqlib: the state directory is owner-only"
mq_setup; chmod 755 "$STATE_DIR"
"$MQ" status mq-test >/dev/null 2>&1
expect "an existing state directory is made 0700" "$(find "$STATE_DIR" -maxdepth 0 -type d -perm 700 | wc -l | tr -d ' ')" "1"
mq_setup; rm -rf "$STATE_DIR"
"$MQ" status mq-test >/dev/null 2>&1
expect "and a new one is created 0700" "$(find "$STATE_DIR" -maxdepth 0 -type d -perm 700 | wc -l | tr -d ' ')" "1"
mq_setup; : >"$FAKE_DIR/not-a-dir"
out="$(MQ_STATE_HOME="$FAKE_DIR/not-a-dir" "$MQ" status mq-test 2>&1)"; rc=$?
expect "a state directory that cannot be secured stops mq" "$rc" "2"
expect_has "and says why" "$out" "cannot secure the state directory"

echo "adapter: the queue's fallback STOP is a stop on its PR"
mq_setup
stop_event "STOP 91: worker died without a stop line" "91 92"
expect_has "runs as a stop event on that PR, not as manual" "$(cat "$STATE_DIR/runs.log")" "event=stop pr=91 model=haiku attempt=1 outcome=ok"

echo "adapter: the queue restarts only after a run that succeeded (docs/adr/0002)"
# restart_setup: a skill copy whose queue registers and sleeps, and a record stopped on 5 with 5 6
# left. restart_event runs that copy's adapter on the matching stop; queue_verdict reads status.
restart_setup() {
  mq_setup; skill_copy; RC="$SKILL_COPY"
  printf '#!/bin/bash\nprintf "status=running\\npid=%%s\\nat=x\\n" "$$" >"$QUEUE_EXIT_FILE"\nsleep 30\n' >"$RC/extras/fullqueue.sh"
  export MQ_KILL_GRACE=1; unset FAKE_CLAUDE_PROPOSE FAKE_CLAUDE_PROPOSE_CALL FAKE_CLAUDE_OUTCOME_1 FAKE_CLAUDE_OUTCOME_2 FAKE_CLAUDE_REPORT_FIRST
  rec_stop "STOP 5: CI failing" "5 6"
}
restart_event() { "$RC/adapters/claude/run.sh" mq-test "STOP 5: CI failing (left: 5 6)" </dev/null 2>/dev/null; }
queue_verdict() { "$MQ" status mq-test 2>/dev/null | head -1 | cut -c1-7; }
# end_queue: stops a queue a test started, and its watchdog
end_queue() {
  local q w; q="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
  w="$(pgrep -f "bin/mq _watch mq-test $q" | head -1)"
  [ -n "$w" ] && kill "$w" 2>/dev/null; [ -n "$q" ] && kill -- "-$q" "$q" 2>/dev/null; return 0
}

restart_setup; expect_has "skill_copy registers its copy for the EXIT trap" "${TMPS[*]}" "$RC"
export FAKE_CLAUDE_PROPOSE="5 6"; restart_event
expect "a run that succeeded and proposed 5 6: the adapter starts the queue" "$(queue_verdict)" "RUNNING"
expect "with exactly those steps" "$(tr '\n' ' ' <"$STATE_DIR/queue.steps")" "5 6 "
expect_has "and says so in state.md" "$(grep '^RESTARTED:' "$STATE_DIR/state.md")" "5 6"
expect "the proposal is used up" "$([ -e "$STATE_DIR/restart.steps" ] && echo left || echo gone)" "gone"
expect_has "the run's outcome is ok" "$(cat "$STATE_DIR/runs.log")" "pr=5 model=haiku attempt=1 outcome=ok"
qpid="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"; sleep 1
expect "the queue still runs after the adapter exited" "$(queue_verdict)" "RUNNING"
wpid="$(pgrep -f "$RC/bin/mq _watch mq-test $qpid" | head -1)"
[ -z "$wpid" ] && wpid="$(pgrep -f "bin/mq _watch mq-test $qpid" | head -1)"
expect "and so does its watchdog" "$([ -n "$wpid" ] && kill -0 "$wpid" 2>/dev/null && echo alive || echo gone)" "alive"
end_queue

# The report says ready-to-restart: yes before the run goes wrong: only the exit status stops it.
restart_setup; export FAKE_CLAUDE_PROPOSE="5 6" FAKE_CLAUDE_REPORT_FIRST=1 FAKE_CLAUDE_OUTCOME=sleep MQ_RUN_TIMEOUT=1; restart_event
expect "a run that proposed a restart and then timed out starts no queue" "$(queue_verdict)" "STOPPED"
expect_has "the BLOCKED line says nothing was restarted, and where the proposal went" \
  "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "nothing was restarted; its proposed restart (5 6) was not started: the run timed out"
expect "the proposal is kept for the person" "$(tr '\n' ' ' <"$STATE_DIR/restart.steps.rejected" 2>/dev/null)" "5 6 "
end_queue; export FAKE_CLAUDE_OUTCOME=ok MQ_RUN_TIMEOUT=20

restart_setup; export FAKE_CLAUDE_PROPOSE="5 6" FAKE_CLAUDE_REPORT_FIRST=1 FAKE_CLAUDE_OUTCOME=fail; restart_event
expect "a run that proposed a restart and then failed starts no queue" "$(queue_verdict)" "STOPPED"
expect_has "and blocks saying so" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "failed (exit 3), so nothing was restarted"
end_queue; export FAKE_CLAUDE_OUTCOME=ok; unset FAKE_CLAUDE_REPORT_FIRST

restart_setup; export FAKE_CLAUDE_PROPOSE="5 6" FAKE_CLAUDE_PROPOSE_CALL=1 FAKE_CLAUDE_OUTCOME_1=needs-advice FAKE_CLAUDE_OUTCOME_2=ok
restart_event
expect "a first attempt's proposal (needs-advice) is dropped: the second attempt proposed none" "$(queue_verdict)" "STOPPED"
expect_has "and the second attempt decided, with no restart" "$(cat "$STATE_DIR/runs.log")" "model=opus attempt=2 outcome=ok"
end_queue

restart_setup; export FAKE_CLAUDE_PROPOSE="5 bogus"; restart_event
expect "a proposal with a line that is not a step starts nothing" "$(queue_verdict)" "STOPPED"
expect_has "and blocks naming the line" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "'bogus' is not a step"
expect_has "logged as a refused restart" "$(cat "$STATE_DIR/runs.log")" "outcome=restart-refused"
end_queue

restart_setup; export FAKE_CLAUDE_PROPOSE="7"; restart_event
expect "a stop run's proposal of a step the queue did not have left starts nothing" "$(queue_verdict)" "STOPPED"
expect_has "and blocks naming it" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "step 7 is not one the queue had left"
end_queue

restart_setup; rec_done; export FAKE_CLAUDE_PROPOSE="5"
"$RC/adapters/claude/run.sh" mq-test "Merge queue: all done" </dev/null 2>/dev/null
expect "a done run's proposal starts nothing: Done never restarts" "$(queue_verdict | cut -c1-4)" "DONE"
expect_has "and blocks saying so" "$(grep '^BLOCKED' "$STATE_DIR/state.md" | tail -1)" "a done event never restarts the queue"
end_queue; unset FAKE_CLAUDE_PROPOSE

restart_setup; printf '5\n6\n' >"$STATE_DIR/restart.steps"; restart_event
expect "a proposal left over from an earlier run is never started" "$(queue_verdict)" "STOPPED"
expect "and is removed before the run" "$([ -e "$STATE_DIR/restart.steps" ] && echo left || echo gone)" "gone"
end_queue
unset FAKE_CLAUDE_PROPOSE FAKE_CLAUDE_PROPOSE_CALL FAKE_CLAUDE_OUTCOME_1 FAKE_CLAUDE_OUTCOME_2 FAKE_CLAUDE_REPORT_FIRST

# A queue that registers, leaves a worker in its group and sleeps, so a test can KILL its root.
worker_queue() {
  printf '#!/bin/bash\nprintf "status=running\\npid=%%s\\nat=x\\n" "$$" >"$QUEUE_EXIT_FILE"\nsleep 60 & echo "$!" >"$FAKE_DIR/worker-pid"\nsleep 60\n' >"$1/extras/fullqueue.sh"
}
echo "mq: a dead queue's surviving workers are stopped before DIED"
mq_setup; skill_copy; c="$SKILL_COPY"; worker_queue "$c"
"$c/bin/mq" start mq-test 5 >/dev/null 2>&1
qpid="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
wait_for "$FAKE_DIR/worker-pid" "" >/dev/null; worker="$(cat "$FAKE_DIR/worker-pid")"
printf 'kill -0 %s 2>/dev/null && echo "alive $1" >"%s/notified" || echo "gone $1" >"%s/notified"\n' "$worker" "$FAKE_DIR" "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
kill -KILL "$qpid"
wait_for "$FAKE_DIR/notified" "DIED" >/dev/null
expect_has "the watchdog notifies DIED only once the dead queue's worker is gone" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "gone DIED"
expect_has "and state.md says the group was reaped" "$(cat "$STATE_DIR/state.md")" "reaped: queue group $qpid is empty"
kill "$worker" 2>/dev/null

echo "mq: the watchdog's DIED goes to the dead queue's hook, even if a start replaces it"
mq_setup; skill_copy; c="$SKILL_COPY"; worker_queue "$c"
# A start that takes the lock the moment the watchdog releases it writes its own notify.cmd: model
# that by swapping the hook inside release_lock, once armed.
cat >>"$c/bin/mqlib.sh" <<'LIB'
eval "orig_$(declare -f release_lock)"
release_lock() {
  orig_release_lock "$@"; local rc=$?
  [ -e "$FAKE_DIR/swap-armed" ] && printf 'echo "new $1" >"%s/notified"' "$FAKE_DIR" >"$STATE/notify.cmd"
  return $rc
}
LIB
"$c/bin/mq" start mq-test 5 >/dev/null 2>&1
qpid="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
wait_for "$FAKE_DIR/worker-pid" "" >/dev/null; worker="$(cat "$FAKE_DIR/worker-pid")"
printf 'echo "old $1" >"%s/notified"\n' "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
touch "$FAKE_DIR/swap-armed"; kill -KILL "$qpid"
wait_for "$FAKE_DIR/notified" "DIED" >/dev/null
expect_has "the DIED runs the hook read under the lock" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "old DIED"
kill "$worker" 2>/dev/null

echo "mq start: a replacement waits until the dead queue's workers are stopped"
mq_setup; skill_copy; c="$SKILL_COPY"; worker_queue "$c"; export MQ_WATCH_INTERVAL=30
"$c/bin/mq" start mq-test 5 >/dev/null 2>&1
old_q="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
wait_for "$FAKE_DIR/worker-pid" "" >/dev/null; worker="$(cat "$FAKE_DIR/worker-pid")"
kill -KILL "$old_q"; sleep 0.2
out="$("$c/bin/mq" start mq-test 6 2>&1)"
expect_has "mq start on a DIED record starts the new queue" "$out" "started mq-test"
expect "after stopping the old queue's worker" "$(kill -0 "$worker" 2>/dev/null && echo alive || echo gone)" "gone"
new_q="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
for w in $(pgrep -f "$c/bin/mq _watch" 2>/dev/null); do kill "$w" 2>/dev/null; done
kill -- "-$new_q" "$new_q" 2>/dev/null; kill "$worker" 2>/dev/null
export MQ_WATCH_INTERVAL=1

echo "mq add: what left the old queue's tree is stopped with its group"
mq_setup; skill_copy; c="$SKILL_COPY"; export MQ_WATCH_INTERVAL=30
printf '#!/bin/bash\nprintf "status=running\\npid=%%s\\nat=x\\n" "$$" >"$QUEUE_EXIT_FILE"\n( sleep 60 & echo "$!" >"$FAKE_DIR/orphan-pid" )\nsleep 60\n' >"$c/extras/fullqueue.sh"
"$c/bin/mq" start mq-test 5 >/dev/null 2>&1
old_q="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
wait_for "$FAKE_DIR/orphan-pid" "" >/dev/null; orphan="$(cat "$FAKE_DIR/orphan-pid")"
rm -f "$FAKE_DIR/orphan-pid"
"$c/bin/mq" add mq-test 6 >/dev/null 2>&1
expect "mq add stops the old queue's reparented worker too" "$(kill -0 "$orphan" 2>/dev/null && echo alive || echo gone)" "gone"
new_q="$(sed -n 's/^pid=//p' "$STATE_DIR/last-exit")"
for w in $(pgrep -f "$c/bin/mq _watch" 2>/dev/null); do kill "$w" 2>/dev/null; done
kill -- "-$new_q" "$new_q" "-$old_q" 2>/dev/null; kill "$orphan" 2>/dev/null
wait_for "$FAKE_DIR/orphan-pid" "" >/dev/null && kill "$(cat "$FAKE_DIR/orphan-pid")" 2>/dev/null
export MQ_WATCH_INTERVAL=1

echo "mq start: registration (docs/adr/0002)"
mq_setup; skill_copy; c="$SKILL_COPY"
printf '#!/bin/bash\nexit 3\n' >"$c/extras/fullqueue.sh"
out="$("$c/bin/mq" start mq-test 5 2>&1)"; rc=$?
expect "a queue that dies before it registers fails the start" "$rc" "1"
expect_has "and says so" "$out" "did not start"
expect_has "and leaves a stopped record naming it, not a running one" "$(cat "$STATE_DIR/last-exit")" "stop=queue did not start"
expect_none "the lock is released" "$STATE_DIR/run.lock"
sleep 2
expect "and no watchdog or agent run follows it" "$(claude_calls)" "0"

mq_setup; skill_copy; c="$SKILL_COPY"
# A queue that takes a second to register, as one waiting on gh would.
cat >"$c/extras/fullqueue.sh" <<'Q'
#!/bin/bash
sleep 1
printf 'status=running\npid=%s\nat=x\n' "$$" >"$QUEUE_EXIT_FILE"
sleep 3
printf 'status=done\npid=%s\nat=x\nstop=\nremaining=\n' "$$" >"$QUEUE_EXIT_FILE"
Q
"$c/bin/mq" start mq-test 5 >"$FAKE_DIR/start-a" 2>&1 & a=$!
sleep 0.2
"$c/bin/mq" start mq-test 6 >"$FAKE_DIR/start-b" 2>&1 & b=$!
wait "$a" "$b"
expect "two starts at once launch one queue" "$(cat "$FAKE_DIR/start-a" "$FAKE_DIR/start-b" | grep -c '^started')" "1"
expect_has "the other is told one runs" "$(cat "$FAKE_DIR/start-a" "$FAKE_DIR/start-b")" "already running"
wait_for "$STATE_DIR/last-exit" "status=done" >/dev/null

echo "mq add"
mq_setup
mkdir -p "$STATE_DIR"; printf -- '--- mq queue x: 1 2\nmerged 1\n' >"$STATE_DIR/queue.log"; printf '1\n2\n' >"$STATE_DIR/queue.steps"
sleep 100 & old=$!
printf 'status=running\npid=%s\nat=2026-12-12T00:00:00Z\n' "$old" >"$STATE_DIR/last-exit"
"$MQ" add mq-test 3 >/dev/null 2>&1
expect "mq add stops the sleeping queue before it returns" "$(kill -0 "$old" 2>/dev/null && echo alive || echo gone)" "gone"
expect "and keeps only the steps not yet merged, plus the new ones" "$(tr '\n' ' ' <"$STATE_DIR/queue.steps")" "2 3 "
wait_for "$STATE_DIR/last-exit" "status=done" >/dev/null 2>&1 || wait_for "$STATE_DIR/last-exit" "status=stopped" >/dev/null 2>&1

mq_setup
printf -- '--- mq queue x: 1 2\nmerged 1\nmerged 2\n' >"$STATE_DIR/queue.log"; printf '1\n2\n' >"$STATE_DIR/queue.steps"
rec_stop "STOP 9: x"; pr 3 APPROVED develop
out="$("$MQ" add mq-test base:3 2>&1)"; rc=$?
expect "mq add with every earlier step done works under bash 3.2 (an empty array)" "$rc" "0"
expect "and runs the new steps only" "$(cat "$STATE_DIR/queue.steps")" "base:3"
wait_for "$STATE_DIR/last-exit" "status=done" >/dev/null 2>&1

mq_setup
printf 'retargeted 12\n--- mq queue x: base:12 13\n' >"$STATE_DIR/queue.log"; printf 'base:12\n13\n' >"$STATE_DIR/queue.steps"
rec_stop "STOP 13: x"; pr 12 APPROVED develop
"$MQ" add mq-test 14 >/dev/null 2>&1
expect "a step an earlier queue did is not done for this one (the log is read from the last marker)" "$(tr '\n' ' ' <"$STATE_DIR/queue.steps")" "base:12 13 14 "
expect_has "mq status shows what this queue has left" "$("$MQ" status mq-test 2>&1)" "pending (this queue's log): "
wait_for "$STATE_DIR/last-exit" "status=" >/dev/null 2>&1; sleep 1

mq_setup
printf 'merged 1\n' >"$STATE_DIR/queue.log"; printf '1\n2\n' >"$STATE_DIR/queue.steps"
expect "a log with no marker counts nothing as done" "$("$MQ" status mq-test 2>&1 | grep '^pending')" "pending (this queue's log): 1 2 "

mq_setup
# A queue whose child's death would run its failure branch, as fullqueue.sh does when chain.sh dies.
# Idle siblings after the watched child: a children-first kill spends a pgrep on each of them
# between the child's death and the queue's, which is the window the failure branch ran in.
cat >"$FAKE_DIR/q.sh" <<'Q'
#!/bin/bash
sleep 100 & w=$!
for _ in 1 2 3 4; do sleep 100 & done
wait "$w"
echo ran >>"$FAKE_DIR/failure-branch"
bash -c "$QUEUE_NOTIFY_CMD" _ "Merge queue: all done"
Q
chmod +x "$FAKE_DIR/q.sh"
printf -- '--- mq queue x: 1\n' >"$STATE_DIR/queue.log"; printf '1\n' >"$STATE_DIR/queue.steps"
QUEUE_NOTIFY_CMD="echo notified >>\"$FAKE_DIR/failure-branch\"" "$FAKE_DIR/q.sh" & old=$!
sleep 0.5
printf 'status=running\npid=%s\nat=2026-12-12T00:00:00Z\n' "$old" >"$STATE_DIR/last-exit"
pr 1 APPROVED develop; jq '.state = "MERGED"' "$FAKE_DIR/pr-1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-1.json"
"$MQ" add mq-test 2 >/dev/null 2>&1
sleep 1
expect_none "mq add freezes the queue before killing its children: its failure branch never runs" "$FAKE_DIR/failure-branch"
wait_for "$STATE_DIR/last-exit" "status=" >/dev/null 2>&1; sleep 1

mq_setup
printf 'status=running\npid=999999\nat=2026-12-12T00:00:00Z\n' >"$STATE_DIR/last-exit"
printf 'printf %%s "$1" >"%s/notified"\n' "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
printf '10\n' >"$STATE_DIR/queue.steps"
"$MQ" _watch mq-test 999999
expect_has "a queue that died without a record notifies DIED" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "DIED"

mq_setup
printf 'status=stopped\npid=999999\nat=x\nstop=STOP 1: x\nremaining=1\n' >"$STATE_DIR/last-exit"
printf 'printf %%s "$1" >"%s/notified"\n' "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
"$MQ" _watch mq-test 999999
expect_none "a queue that wrote its own exit is not notified twice" "$FAKE_DIR/notified"

echo "mq: a pid reused by another process is not the queue"
setup; touch "$FAKE_DIR/hold"
( unset REPO; "$X/fullqueue.sh" base:10 >/dev/null 2>&1 ) & fq=$!
wait_for "$FAKE_DIR/last-exit" "started=" >/dev/null
expect_has "fullqueue.sh records its start time, and status.sh reads it back as the queue" "$("$X/status.sh" "$FAKE_DIR/last-exit")" "RUNNING"
rm -f "$FAKE_DIR/hold"; wait "$fq" 2>/dev/null
mq_setup
sleep 100 & other=$!
printf 'status=running\npid=%s\nstarted=Sat Jan 1 00:00:00 2000\nat=2026-12-12T00:00:00Z\n' "$other" >"$STATE_DIR/last-exit"
expect_has "a running record whose pid has another start time is DIED" "$("$MQ" status mq-test 2>&1 | head -1)" "is now another process"
printf -- '--- mq queue x: base:3\n' >"$STATE_DIR/queue.log"; : >"$STATE_DIR/queue.steps"; pr 3 APPROVED develop
out="$("$MQ" add mq-test base:3 2>&1)"; rc=$?
expect "mq add starts the new queue" "$rc" "0"
expect "and never signals the process that has the old pid" "$(kill -0 "$other" 2>/dev/null && echo alive || echo gone)" "alive"
wait_for "$STATE_DIR/last-exit" "status=done" >/dev/null 2>&1; sleep 1
printf 'status=running\npid=%s\nstarted=Sat Jan 1 00:00:00 2000\nat=x\n' "$other" >"$STATE_DIR/last-exit"
printf 'printf %%s "$1" >"%s/notified"\n' "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
"$MQ" _watch mq-test "$other"
expect_has "the watchdog reports the queue DIED" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "DIED"
expect "without signalling that process" "$(kill -0 "$other" 2>/dev/null && echo alive || echo gone)" "alive"
printf 'status=running\npid=%s\nstarted=%s\nat=x\n' "$other" "$(bash -c '. "$1"; proc_start "$2"' _ "$LIB" "$other")" >"$STATE_DIR/last-exit"
expect_has "the same pid with its own start time is RUNNING" "$("$MQ" status mq-test 2>&1 | head -1)" "RUNNING"
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null

echo "mq answer"
mq_setup
printf '# state\n\nBLOCKED: which branch?\n' >"$STATE_DIR/state.md"
out="$("$MQ" answer mq-test "use option a" 2>&1)"
expect_has "mq answer records the answer" "$(cat "$STATE_DIR/state.md")" "use option a"
expect "and launches a run on the answer" "$(wait_for "$STATE_DIR/runs.log" "event=answer" && echo yes)" "yes"

mq_setup; skill_copy; c="$SKILL_COPY"
printf '#!/bin/bash\necho "frozen $*" >>"%s/frozen-adapter"\n' "$FAKE_DIR" >"$c/adapters/claude/run.sh"
printf '%s\n' "$c" >"$STATE_DIR/run.path"
"$MQ" answer mq-test "use option b" >/dev/null 2>&1
expect "an answer runs the adapter of the queue's frozen copy, as its notifications do" \
  "$(wait_for "$FAKE_DIR/frozen-adapter" "frozen mq-test answer" && echo yes)" "yes"

mq_setup
printf '# state\n\nBLOCKED: which branch?\n' >"$STATE_DIR/state.md"; chmod 444 "$STATE_DIR/state.md"
out="$("$MQ" answer mq-test "use option c" 2>&1)"; rc=$?
chmod 644 "$STATE_DIR/state.md"; sleep 1
expect "an answer that cannot be saved fails" "$rc" "1"
expect_has "and says so" "$out" "could not be saved"
expect "and launches no run" "$(grep -qs 'event=answer' "$STATE_DIR/runs.log" && echo ran || echo none)" "none"
expect_none "and releases the lock" "$STATE_DIR/run.lock"

mq_setup
rec_done
expect_has "mq status prints the verdict" "$("$MQ" status mq-test 2>&1)" "DONE"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
