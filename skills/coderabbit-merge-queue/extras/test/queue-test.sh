#!/bin/bash
# SC1091: the scripts under test are sourced from a path chosen at run time. SC2016: the fake scripts are written
# in single quotes on purpose, so their $ expand when they run. SC2030/SC2031: SECONDS is the clock the tests move.
# shellcheck disable=SC1091,SC2016,SC2030,SC2031
# Tests for the merge-queue scripts, against a fake `gh` (test/fake-gh) and JSON fixtures.
#   extras/test/queue-test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; X="$(dirname "$HERE")"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()      { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_file() { if [ -e "$2" ]; then ok "$1"; else bad "$1: no $2"; fi; }
expect_none() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1: $2 exists"; fi; }

SINCE="2026-11-01T09:00:00Z"
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT
setup() {
  FAKE_DIR="$(mktemp -d)"; export FAKE_DIR; TMPS+=("$FAKE_DIR")
  mkdir "$FAKE_DIR/bin"; ln -s "$HERE/fake-gh" "$FAKE_DIR/bin/gh"
  export PATH="$FAKE_DIR/bin:$PATH" POLL=0 RESOLVE_WAIT=0 SETTLE_WAIT=0 REVIEW_WAIT=2 CHECKS_TIMEOUT=60 RETARGET_WAIT=0 MARGIN=0 RATE_MARGIN=0 MERGEABLE_POLL=0 STAMP="$FAKE_DIR/stamp" QUEUE_TRACKED=1 QUEUE_NOTIFY_CMD="" QUEUE_EXIT_FILE="$FAKE_DIR/last-exit" QUEUE_NO_CAFFEINATE=1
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
REQ_PASS='[{"name":"build","bucket":"pass","required":true}]'
DEPENDABOT_QUEUED='{"name":".github/dependabot.yml","bucket":"pending","required":false}'

echo "fullreview.sh"
setup; pr 1 APPROVED; checks 1 "[{\"name\":\"build\",\"bucket\":\"pass\",\"required\":true},$DEPENDABOT_QUEUED]"
out="$(cd / && "$X/fullreview.sh" 1 "$SINCE")"
expect_has "an approved PR merges although a check nothing requires never leaves the queue" "$out" "merged 1"
expect_file "and the merge was asked for" "$FAKE_DIR/merged-1"
expect_has "it asks gh for the required checks only" "$(cat "$FAKE_DIR/log")" "pr checks 1 --required"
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
expect_has "with a new request" "$(cat "$FAKE_DIR/log")" "pr comment 40 --body @coderabbitai full review"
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
QUEUE_NO_CAFFEINATE="" BASE_BRANCH=develop "$X/fullqueue.sh" base:72 >/dev/null 2>&1; sleep 1
args="$(cat "$FAKE_DIR/caffeinate-args" 2>/dev/null)"
expect_has "the queue asks caffeinate to keep the Mac awake (idle sleep stalls its waits)" "$args" "-i"
expect_has "for as long as the queue's own process lives" "$args" "-w"

setup; pr 73 APPROVED develop
printf '#!/bin/bash\necho called >"$FAKE_DIR/caffeinate-args"\n' >"$FAKE_DIR/bin/caffeinate"; chmod +x "$FAKE_DIR/bin/caffeinate"
QUEUE_NO_CAFFEINATE=1 BASE_BRANCH=develop "$X/fullqueue.sh" base:73 >/dev/null 2>&1; sleep 1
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

setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Minor** · y"; write_find 56
pr 56 CHANGES_REQUESTED; checks 56 "$REQ_PASS"
out="$(MAX_ROUNDS=10 FIX_ALL_THROUGH=1 REPO=o/r "$X/fullreview.sh" 56 "$SINCE")"
expect_has "past fix_all_through_round with no Major the stop says to file issues" "$out" "ISSUES majors=0: past round 1 with no Major"
add_find 3 20 "Major** · z"; write_find 56
out="$(MAX_ROUNDS=10 FIX_ALL_THROUGH=1 REPO=o/r "$X/fullreview.sh" 56 "$SINCE")"
expect_has "past it with a Major every valid finding is fixed" "$out" "round=2/10"
setup; mkdir "$FAKE_DIR/api"; findings_reset; add_find 1 10 "Minor** · x"; add_find 2 20 "Minor** · y"; add_reply 3 1; add_reply 4 2; write_find 57; echo 0 >"$FAKE_DIR/stamp"
pr 57 CHANGES_REQUESTED; checks 57 "$REQ_PASS"; echo '{"reviews":[],"comments":[],"reviewDecision":"APPROVED","headRefOid":"abc","baseRefName":"develop"}' >"$FAKE_DIR/pr-57.json"
out="$(MAX_ROUNDS=10 FIX_ALL_THROUGH=1 REPO=o/r "$X/nextpr.sh" 57 3600)"
expect_has "past it with no Major and every finding answered nextpr resolves and merges" "$out" "merged 57"
expect "with no further review" "$(grep -c 'full review' "$FAKE_DIR/log")" "0"

fresh() { jq '.reviews[0].submittedAt = "2099-01-01T00:00:00Z"' "$FAKE_DIR/pr-$1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-$1.json"; }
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

# ---- mq, the Claude adapter, the lock ----------------------------------------------------
ADAPTER="$(dirname "$X")/adapters/claude/run.sh"
MQ="$(dirname "$X")/bin/mq"
mq_setup() {
  setup
  mkdir -p "$FAKE_DIR/profiles" "$FAKE_DIR/wt"
  cp "$HERE/fake-claude" "$FAKE_DIR/bin/claude"; chmod +x "$FAKE_DIR/bin/claude"
  printf 'REPO=o/r\nBASE_BRANCH=develop\nBUILD_ALLOW="./gradlew:*"\nCOPY_FILES=""\n' >"$FAKE_DIR/profiles/example-test.env"
  export MQ_PROFILE_DIR="$FAKE_DIR/profiles" MQ_STATE_HOME="$FAKE_DIR/state" MQ_CACHE_HOME="$FAKE_DIR/cache" \
    MQ_WORKTREE="$FAKE_DIR/wt" MQ_WATCH_INTERVAL=1 LOCK_WAIT=20 WINDOW=0 MQ_RUN_TIMEOUT=20 FAKE_CLAUDE_OUTCOME=ok
  unset FAKE_CLAUDE_SLEEP
  STATE_DIR="$FAKE_DIR/state/example-test"
}
# wait_for FILE TEXT: up to ~10 s
wait_for() { local _; for _ in $(seq 1 100); do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
claude_calls() { cat "$FAKE_DIR/claude-count" 2>/dev/null || echo 0; }

echo "adapter: run.sh"
mq_setup
"$ADAPTER" example-test "STOP 12: CI failing (left: 12 13)" </dev/null
expect "one claude run for one stop" "$(claude_calls)" "1"
args="$(cat "$FAKE_DIR/claude-args-1")"
expect_has "the first strike runs on the cheap model" "$args" "haiku"
expect_has "with the adapter's allowlist" "$args" "--settings"
expect_has "and no MCP servers" "$args" "--strict-mcp-config"
expect_has "in dontAsk mode, which denies what is not allowed" "$args" "dontAsk"
expect "never bypassing permissions" "$(grep -ci 'bypass\|dangerously' "$FAKE_DIR/claude-args-1" "$STATE_DIR/run-settings.json" | awk -F: '{s+=$2} END{print s}')" "0"
prompt="$(cat "$FAKE_DIR/claude-prompt-1")"
expect_has "the prompt is RUNBOOK.md" "$prompt" "# Merge-queue runbook"
expect_has "and names the profile, the event and the model" "$prompt" "EVENT=stop PROFILE=example-test MODEL=haiku"
expect_has "and the stop line" "$prompt" "STOP 12: CI failing"
expect_has "the allowlist adds the profile's build command" "$(cat "$STATE_DIR/run-settings.json")" "Bash(./gradlew:*)"
expect_has "the adapter writes one line to runs.log" "$(cat "$STATE_DIR/runs.log")" "event=stop pr=12 model=haiku attempt=1 outcome=ok"
expect_has "the report from the run lands in state.md" "$(cat "$STATE_DIR/state.md")" "ready-to-restart: yes"
expect_has "the run is told where mq is" "$(cat "$FAKE_DIR/claude-env-1")" "PATH_HAS_MQ=yes"

echo "adapter: model escalation by strikes"
mq_setup
for _ in 1 2; do "$ADAPTER" example-test "STOP 30: CI failing" </dev/null; done
expect "strikes 0 and 1 run on haiku" "$(grep -lx haiku "$FAKE_DIR/claude-args-1" "$FAKE_DIR/claude-args-2" | wc -l | tr -d ' ')" "2"
"$ADAPTER" example-test "STOP 30: CI failing" </dev/null
expect_has "strike 2 runs on opus" "$(cat "$FAKE_DIR/claude-args-3")" "opus"
"$ADAPTER" example-test "STOP 30: CI failing" </dev/null
expect "strike 3 is blocked without a run" "$(claude_calls)" "3"
expect_has "and writes BLOCKED for a person" "$(cat "$STATE_DIR/state.md")" "BLOCKED: PR 30 stopped the queue 3 times"

echo "adapter: needs-advice escalates once, then blocks"
mq_setup; export FAKE_CLAUDE_OUTCOME=needs-advice
"$ADAPTER" example-test "STOP 20: review state=CHANGES_REQUESTED inline=1" </dev/null
expect "haiku then opus: two runs for one event" "$(claude_calls)" "2"
expect_has "the second is on opus" "$(cat "$FAKE_DIR/claude-args-2")" "opus"
expect_has "runs.log records the escalation as attempt 2" "$(cat "$STATE_DIR/runs.log")" "pr=20 model=opus attempt=2 outcome=needs-advice"
expect_has "opus returning needs-advice blocks" "$(cat "$STATE_DIR/state.md")" "BLOCKED: opus returned needs-advice"
export FAKE_CLAUDE_OUTCOME=ok

echo "adapter: needs-user blocks at once"
mq_setup; export FAKE_CLAUDE_OUTCOME=needs-user
"$ADAPTER" example-test "STOP 21: merge refused" </dev/null
expect "one run, no escalation" "$(claude_calls)" "1"
expect_has "the question goes to state.md as BLOCKED" "$(cat "$STATE_DIR/state.md")" "BLOCKED: which branch should win?"
export FAKE_CLAUDE_OUTCOME=ok

echo "adapter: done runs on haiku and carries the done prompt"
mq_setup
"$ADAPTER" example-test "Merge queue: all done" </dev/null
expect_has "done is a haiku run" "$(cat "$FAKE_DIR/claude-args-1")" "haiku"
expect_has "and says so in the prompt" "$(cat "$FAKE_DIR/claude-prompt-1")" "EVENT=done"

echo "adapter: a run past its timeout is killed and blocks"
mq_setup; export FAKE_CLAUDE_OUTCOME=sleep MQ_RUN_TIMEOUT=1
start=$SECONDS; "$ADAPTER" example-test "STOP 40: CI failing" </dev/null; elapsed=$((SECONDS - start))
expect "the timeout is enforced (run returns within 10 s)" "$([ "$elapsed" -lt 10 ] && echo yes || echo no)" "yes"
expect_has "runs.log says timeout" "$(cat "$STATE_DIR/runs.log")" "outcome=timeout"
expect_has "and state.md says it blocked" "$(cat "$STATE_DIR/state.md")" "ran past 1s"
export FAKE_CLAUDE_OUTCOME=ok MQ_RUN_TIMEOUT=20

echo "adapter: one run per profile"
mq_setup
sleep 60 & live=$!
mkdir -p "$STATE_DIR/lock"; echo "$live" >"$STATE_DIR/lock/pid"
LOCK_WAIT=1 "$ADAPTER" example-test "STOP 50: CI failing" </dev/null >/dev/null 2>&1; rc=$?
expect "a held lock makes the second event wait, then skip (75)" "$rc" "75"
expect_has "and the skip is logged" "$(cat "$STATE_DIR/runs.log")" "outcome=skipped-locked"
expect "no claude run started under a held lock" "$(claude_calls)" "0"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
rm -rf "$STATE_DIR/lock"

mq_setup
mkdir -p "$STATE_DIR/lock"; echo 999999 >"$STATE_DIR/lock/pid"
"$ADAPTER" example-test "STOP 51: CI failing" </dev/null
expect "a lock whose pid is gone is stale and taken" "$(claude_calls)" "1"

echo "adapter: two events never run at once"
mq_setup; export FAKE_CLAUDE_SLEEP=1
"$ADAPTER" example-test "STOP 60: CI failing" </dev/null & a=$!
"$ADAPTER" example-test "STOP 61: CI failing" </dev/null & b=$!
wait "$a" "$b"
expect "the two runs did not overlap (start, end, start, end)" "$(tr '\n' ' ' <"$FAKE_DIR/overlap.log")" "start end start end "
unset FAKE_CLAUDE_SLEEP

echo "mq"
mq_setup
out="$("$MQ" start no-such-profile 1 2>&1)"; rc=$?
expect "mq start with no profile refuses (usage, 2)" "$rc" "2"
expect_has "and says where the profile should be" "$out" "no profile"

mq_setup
pr 10 APPROVED develop
"$MQ" start example-test base:10 >/dev/null 2>&1; rc=$?
expect "mq start with a profile starts the queue" "$rc" "0"
expect "the steps are written" "$(cat "$STATE_DIR/queue.steps")" "base:10"
expect_has "state.md gets the start line" "$(cat "$STATE_DIR/state.md")" "start: base:10"
expect_has "the notify hook names the frozen adapter" "$(cat "$STATE_DIR/notify.cmd")" "adapters/claude/run.sh"
expect "the queue finishes and its done line runs an agent (haiku)" "$(wait_for "$STATE_DIR/runs.log" "event=done" && echo yes)" "yes"
expect_has "the done run's line is in runs.log" "$(cat "$STATE_DIR/runs.log")" "event=done"
expect "a run copy was made under the cache, never over an old one" "$(find "$FAKE_DIR/cache" -maxdepth 1 -name "example-test-*" 2>/dev/null | wc -l | tr -d ' ')" "1"
expect "and the pre-review skill is frozen into it, for preflight" "$(find "$FAKE_DIR/cache"/example-test-*/pre-review/bin -name prereview 2>/dev/null | wc -l | tr -d ' ')" "1"

mq_setup
printf 'status=running\npid=%s\nat=2026-12-12T00:00:00Z\n' "$$" >"$FAKE_DIR/.rec" && mkdir -p "$STATE_DIR" && cp "$FAKE_DIR/.rec" "$STATE_DIR/last-exit"
out="$("$MQ" start example-test 10 2>&1)"; rc=$?
expect "mq start refuses while a queue runs" "$rc" "1"
expect_has "and says to use mq add" "$out" "use mq add"

mq_setup
mkdir -p "$STATE_DIR"; printf 'merged 1\n' >"$STATE_DIR/queue.log"; printf '1\n2\n' >"$STATE_DIR/queue.steps"
sleep 100 & old=$!
printf 'status=running\npid=%s\nat=2026-12-12T00:00:00Z\n' "$old" >"$STATE_DIR/last-exit"
"$MQ" add example-test 3 >/dev/null 2>&1
sleep 1
expect "mq add stops the sleeping queue" "$(kill -0 "$old" 2>/dev/null && echo alive || echo gone)" "gone"
expect "and keeps only the steps not yet merged, plus the new ones" "$(tr '\n' ' ' <"$STATE_DIR/queue.steps")" "2 3 "
wait_for "$STATE_DIR/last-exit" "status=done" >/dev/null 2>&1 || wait_for "$STATE_DIR/last-exit" "status=stopped" >/dev/null 2>&1

mq_setup
mkdir -p "$STATE_DIR"; printf 'status=running\npid=999999\nat=2026-12-12T00:00:00Z\n' >"$STATE_DIR/last-exit"
printf 'printf %%s "$1" >"%s/notified"\n' "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
printf '10\n' >"$STATE_DIR/queue.steps"
"$MQ" _watch example-test 999999
expect_has "a queue that died without a record notifies DIED" "$(cat "$FAKE_DIR/notified" 2>/dev/null)" "DIED"

mq_setup
mkdir -p "$STATE_DIR"; printf 'status=stopped\npid=999999\nat=x\nstop=STOP 1: x\nremaining=1\n' >"$STATE_DIR/last-exit"
printf 'printf %%s "$1" >"%s/notified"\n' "$FAKE_DIR" >"$STATE_DIR/notify.cmd"
"$MQ" _watch example-test 999999
expect_none "a queue that wrote its own exit is not notified twice" "$FAKE_DIR/notified"

mq_setup
mkdir -p "$STATE_DIR"; printf '# state\n\nBLOCKED: which branch?\n' >"$STATE_DIR/state.md"
"$ADAPTER" example-test "STOP 70: CI failing" </dev/null >/dev/null 2>&1 & 
wait
out="$("$MQ" answer example-test "use option a" 2>&1)"
expect_has "mq answer records the answer" "$(cat "$STATE_DIR/state.md")" "use option a"
expect "and launches a run on the answer" "$(wait_for "$STATE_DIR/runs.log" "event=answer" && echo yes)" "yes"

mq_setup
mkdir -p "$STATE_DIR"; printf 'status=done\nat=2026-12-12T00:00:00Z\n' >"$STATE_DIR/last-exit"
expect_has "mq status prints the verdict" "$("$MQ" status example-test 2>&1)" "DONE"

# The Policy, Preflight, supervisor, lane, bot-sweep, installer and pre-review suites run in their own shells (they build their own fakes and git repos);
# their counts are added to this one's.
for suite in "$HERE/policy-preflight-test.sh" "$HERE/supervisor-test.sh" "$HERE/lane-test.sh" "$HERE/bots-test.sh" "$HERE/install-test.sh" "$X/../../coderabbit-pre-review/test/prereview-test.sh"; do
  if [ ! -x "$suite" ]; then
    # The pre-review skill is a sibling; a copy of this skill alone has no such suite, and that is not a failure.
    case "$suite" in */coderabbit-pre-review/*) echo; echo "  skipped: coderabbit-pre-review is not installed beside this skill"; continue ;; esac
    bad "suite $suite is missing"; continue
  fi
  echo; basename "$suite"
  sout="$("$suite" 2>&1)"; src=$?
  sed -n '/^  FAIL /p' <<<"$sout"
  p="$(sed -n 's/^\([0-9]*\) passed, \([0-9]*\) failed$/\1/p' <<<"$sout")"
  f="$(sed -n 's/^\([0-9]*\) passed, \([0-9]*\) failed$/\2/p' <<<"$sout")"
  echo "  $p passed, $f failed"
  pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0}))
  [ "$src" -eq 0 ] || [ "${f:-0}" -gt 0 ] || bad "$(basename "$suite") exited $src"
done

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
