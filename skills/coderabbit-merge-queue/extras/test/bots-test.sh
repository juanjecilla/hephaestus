#!/bin/bash
# SC2016: fixtures are written in single quotes on purpose. SC2030/SC2031: the variables a test sets are read by the next.
# shellcheck disable=SC2016,SC2030,SC2031
# Tests for the dependency-bot sweep (bin/mqbots, `mq bots`) and its bot Fix run (adapters/claude/fix.sh --bot),
# against bots-fake-gh, fake-claude and a local git checkout with a bare origin. Run by queue-test.sh; alone too:
#   extras/test/bots-test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; X="$(dirname "$HERE")"; SKILL="$(dirname "$X")"
MQ="$SKILL/bin/mq"; FIX="$SKILL/adapters/claude/fix.sh"
unset MQ_POLICY MQ_PREFLIGHT PREFLIGHT PREREVIEW PREFLIGHT_GIT_DIR REPO_DIR MQ_RUN MQ_STOP_ALL MQ_PROFILE \
  QUEUE_NOTIFY_CMD MQ_FIX_SYNC GH_TOKEN GITHUB_TOKEN MQ_MODEL_BOT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()      { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_lacks() { if ! grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' in: $2"; fi; }
expect_file() { if [ -e "$2" ]; then ok "$1"; else bad "$1: no $2"; fi; }
expect_none() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1: $2 exists"; fi; }
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT
BOT='dependabot[bot]'

setup() {
  FAKE_DIR="$(mktemp -d)"; export FAKE_DIR; TMPS+=("$FAKE_DIR")
  mkdir -p "$FAKE_DIR/bin" "$FAKE_DIR/api" "$FAKE_DIR/profiles"
  cp "$HERE/bots-fake-gh" "$FAKE_DIR/bin/gh"; chmod +x "$FAKE_DIR/bin/gh"
  cp "$HERE/fake-claude" "$FAKE_DIR/bin/claude"; chmod +x "$FAKE_DIR/bin/claude"
  printf 'REPO=o/r\nBASE_BRANCH=main\nMQ_COMMIT_EMAIL=1+bot@users.noreply.github.com\nBUILD_ALLOW=""\n' >"$FAKE_DIR/profiles/t.env"
  policy_set '["dependabot[bot]"]' false false
  echo '[]' >"$FAKE_DIR/prs.json"
  export PATH="$FAKE_DIR/bin:$PATH" MQ_PROFILE_DIR="$FAKE_DIR/profiles" MQ_STATE_HOME="$FAKE_DIR/state" \
    MQ_CACHE_HOME="$FAKE_DIR/cache" MQ_POLICY="$FAKE_DIR/policy.yml" MQ_PROFILE=t \
    QUEUE_NOTIFY_CMD='printf "%s\n" "$1" >>"$FAKE_DIR/notified"' DIR_LOCK_WAIT=0 \
    MQ_FIX_WORKTREE_ROOT="$FAKE_DIR/wt" MQ_FIX_PASS_ENV="FAKE_DIR FAKE_CLAUDE_REPORT FAKE_CLAUDE_OUTCOME" MQ_FIX_TIMEOUT=30
  unset FAKE_CLAUDE_REPORT FAKE_CLAUDE_OUTCOME
  RUN="$FAKE_DIR/state/t/run"
}
# policy_set LOGINS_JSON MERGE_WITHOUT_REVIEW FIX_RUN: the Policy the sweep reads (the base branch's, via MQ_POLICY)
policy_set() {
  printf 'bots:\n  merge_when_green: true\n  logins: %s\n  merge_without_review: %s\n  fix_run: %s\n' "$1" "$2" "$3" >"$FAKE_DIR/policy.yml"
}
# add_pr N LOGIN MSS [DECISION] [DRAFT] [BRANCH]: a PR in the base's open list, and what `gh pr view N` sees
add_pr() {
  local n="$1" login="$2" mss="$3" dec="${4-APPROVED}" draft="${5:-false}" br="${6:-feat-$1}"
  jq --argjson n "$n" --arg a "$login" --arg m "$mss" --arg b "$br" \
    '. + [{number:$n, author:{login:$a}, headRefName:$b, mergeStateStatus:$m, isDraft:false}]' "$FAKE_DIR/prs.json" >"$FAKE_DIR/.p" \
    && mv "$FAKE_DIR/.p" "$FAKE_DIR/prs.json"
  jq -n --arg a "$login" --arg d "$dec" --arg m "$mss" --argjson dr "$draft" --arg b "$br" \
    '{state:"OPEN", isDraft:$dr, isCrossRepository:false, author:{login:$a}, reviewDecision:$d, mergeStateStatus:$m,
      headRefName:$b, headRefOid:"0000000000000000000000000000000000000000", headRepositoryOwner:{login:"o"}}' >"$FAKE_DIR/pr-$n.json"
}
# checks N BUCKET...: the required checks of N, one per bucket given (pass, fail, pending)
checks() {
  local n="$1" i=0 out='[]'; shift
  for b in "$@"; do i=$((i + 1)); out="$(jq --arg b "$b" --arg name "check$i" '. + [{name:$name, bucket:$b}]' <<<"$out")"; done
  printf '%s\n' "$out" >"$FAKE_DIR/checks-$n.json"
}
sweep() { "$MQ" bots -p t; }
glog() { cat "$FAKE_DIR/log" 2>/dev/null; }
bots_log() { cat "$RUN/bots.log" 2>/dev/null; }
# the 1-based line of the first log line matching $1, or 0
line_of() { grep -nF -- "$1" "$FAKE_DIR/log" 2>/dev/null | head -1 | cut -d: -f1; }

echo "mq bots: the sweep (bin/mqbots)"
setup
add_pr 1 "$BOT" CLEAN;    checks 1 pass
add_pr 2 "$BOT" CLEAN;    checks 2 pass
add_pr 3 "$BOT" CLEAN;    checks 3 pending
add_pr 4 "$BOT" BEHIND;   checks 4 pass
add_pr 5 "$BOT" CLEAN;    checks 5 pass fail
add_pr 6 alice CLEAN;     checks 6 pass                     # a person's PR: not in the bots' list at all
add_pr 7 "$BOT" CLEAN;    checks 7 pass; jq '.author.login = "alice"' "$FAKE_DIR/pr-7.json" >"$FAKE_DIR/.v" && mv "$FAKE_DIR/.v" "$FAKE_DIR/pr-7.json"
out="$(sweep 2>&1)"; rc=$?
expect "the sweep exits 0" "$rc" 0
expect_file "a green, approved bot PR merges" "$FAKE_DIR/merged-1"
expect_file "the next one merges too, once the first one is gone" "$FAKE_DIR/merged-2"
expect "merges happen one at a time, the list read again between them" \
  "$(awk -v a="pr merge 1" -v b="pr merge 2" '/^pr merge 1/{m1=NR} /^pr list/{if(m1&&!l){l=NR}} /^pr merge 2/{ if (m1 && l && NR>l) print "yes"}' "$FAKE_DIR/log")" "yes"
expect_none "a pending required check is skipped" "$FAKE_DIR/merged-3"
expect_has "and recorded as pending" "$(bots_log)" "pr=3 outcome=pending"
expect_has "a BEHIND PR gets update-branch" "$(glog)" "pr update-branch 4"
expect_none "and is not merged in the same sweep" "$FAKE_DIR/merged-4"
expect_has "recorded as updated" "$(bots_log)" "pr=4 outcome=updated"
expect_none "a red required check is not merged" "$FAKE_DIR/merged-5"
expect_file "and goes to the inbox" "$RUN/inbox/5.md"
expect_has "recorded as red" "$(bots_log)" "pr=5 outcome=red"
expect_has "the inbox is announced" "$(cat "$FAKE_DIR/notified")" "PR #5 red"
expect_none "a person's PR is never merged by the sweep" "$FAKE_DIR/merged-6"
expect_none "a PR whose author re-reads as a person is refused" "$FAKE_DIR/merged-7"
expect_has "and recorded as refused" "$(bots_log)" "pr=7 outcome=refused"
expect_has "the merges are announced" "$(cat "$FAKE_DIR/notified")" "bots #1 merged"
expect_lacks "no merge ever carries --admin" "$(glog)" "--admin"
expect_none "and the admin flag was never passed to the fake" "$FAKE_DIR/admin-used"
expect_lacks "no --auto either" "$(glog)" "--auto"
expect_has "each merge is squash" "$(glog)" "pr merge 1 -R o/r --squash"

echo "mq bots: a second sweep on the same day"
before="$(grep -c 'PR #5 red' "$FAKE_DIR/notified")"
sweep >/dev/null 2>&1
expect "the red PR is not announced twice" "$(grep -c 'PR #5 red' "$FAKE_DIR/notified")" "$before"
expect_has "the pending one is still pending" "$(bots_log)" "pr=3 outcome=pending"

echo "mq bots: the kill switch"
setup; add_pr 1 "$BOT" CLEAN; checks 1 pass; mkdir -p "$FAKE_DIR/state/t/run"; date >"$FAKE_DIR/state/t/run/STOP_ALL"
out="$(sweep 2>&1)"; rc=$?
expect "a sweep with the kill switch on exits 3" "$rc" 3
expect_none "and merges nothing" "$FAKE_DIR/merged-1"
expect_lacks "and asks GitHub nothing" "$(glog)" "pr merge"
setup; add_pr 1 "$BOT" CLEAN; checks 1 pass
out="$(MQ_STOP_ALL=1 sweep 2>&1)"; rc=$?
expect "MQ_STOP_ALL is the same switch" "$rc" 3
expect_none "and merges nothing under it" "$FAKE_DIR/merged-1"

echo "mq bots: policy and failures"
setup; policy_set '["dependabot[bot]"]' true false
add_pr 8 "$BOT" CLEAN "" ; checks 8 pass
sweep >/dev/null 2>&1
expect_file "merge_without_review lets a green PR without an approval merge" "$FAKE_DIR/merged-8"
setup; add_pr 8 "$BOT" CLEAN "" ; checks 8 pass
sweep >/dev/null 2>&1
expect_none "without it, a PR without an approval waits" "$FAKE_DIR/merged-8"
expect_has "and is recorded as awaiting-review" "$(bots_log)" "pr=8 outcome=awaiting-review"
setup; add_pr 1 "$BOT" CLEAN; checks 1 pass; touch "$FAKE_DIR/fail-merge"
sweep >/dev/null 2>&1; rc=$?
expect "a refused merge does not stop the sweep" "$rc" 0
expect_has "and is recorded and announced" "$(bots_log)" "pr=1 outcome=merge-refused"
setup; add_pr 1 "$BOT" BEHIND; checks 1 pass; touch "$FAKE_DIR/fail-update"
sweep >/dev/null 2>&1
expect_has "a refused update-branch is recorded" "$(bots_log)" "pr=1 outcome=update-failed"
setup; add_pr 1 "$BOT" CLEAN; checks 1 pass; add_pr 2 "$BOT" CLEAN ""; checks 2 pass
add_pr 3 "$BOT" CLEAN APPROVED true; checks 3 pass
sweep >/dev/null 2>&1
expect_none "a draft bot PR is skipped" "$FAKE_DIR/merged-3"
expect_has "and recorded as skipped" "$(bots_log)" "pr=3 outcome=skipped"
setup; touch "$FAKE_DIR/fail-list"
out="$(sweep 2>&1)"; rc=$?
expect "a failed list stops the sweep with exit 1" "$rc" 1
expect_lacks "and merges nothing" "$(glog)" "pr merge"
setup; add_pr 1 "$BOT" CLEAN; checks 1 pass
mkdir -p "$FAKE_DIR/state/t/run"; mkdir "$FAKE_DIR/state/t/run/bots.lock"; echo $$ >"$FAKE_DIR/state/t/run/bots.lock/pid"
out="$(sweep 2>&1)"; rc=$?
expect "a second sweep while one runs exits 1" "$rc" 1
expect_none "and merges nothing" "$FAKE_DIR/merged-1"
rm -rf "$FAKE_DIR/state/t/run/bots.lock"

echo "mq bots: the bot Fix run (fix.sh --bot)"
setup
export REPO_DIR="$FAKE_DIR/checkout"; SORIGIN="$FAKE_DIR/origin.git"
git init -q --bare -b main "$SORIGIN"; git clone -q "$SORIGIN" "$REPO_DIR" 2>/dev/null
( cd "$REPO_DIR" && git checkout -q -b main && echo x >README && git add README \
  && git -c user.email=base@x -c user.name=b commit -qm init && git push -q origin main \
  && git checkout -q -b feat-9 && echo lock >yarn.lock && git add yarn.lock \
  && git -c user.email=bot@x -c user.name=b commit -qm 'bump' && git push -q origin feat-9 ) 2>/dev/null
policy_set '["dependabot[bot]"]' false true
add_pr 9 "$BOT" CLEAN APPROVED false feat-9; checks 9 fail
printf '[{"name":"yarn.lock check","bucket":"fail"}]\n' >"$FAKE_DIR/checks-9.json"
REGEN_YARN_LOCK="" FAKE_CLAUDE_REPORT=$'pr: 9\npushed: none\nreplies: 0\nissues: none\nready-to-restart: yes\nneeds-advice: none\nneeds-user: none' \
  sweep >/dev/null 2>&1; rc=$?
expect "a red bot PR with fix_run runs the sweep to the end" "$rc" 0
expect_file "the bot Fix run was launched" "$FAKE_DIR/claude-prompt-1"
expect_has "its brief names the bot PR" "$(cat "$FAKE_DIR/claude-prompt-1")" "Bot PR #9: dependency-bot Fix run"
expect_has "the brief fences the failing check names as data" "$(cat "$FAKE_DIR/claude-prompt-1")" "BOT-DATA"
expect_has "the run is the bot kind" "$(cat "$RUN/fix.log")" "kind=bot"
expect_lacks "the bot PR is never drafted or readied" "$(glog)" "pr ready"
expect_has "recorded as a fix run" "$(bots_log)" "pr=9 outcome=fix-run"
expect_none "and not merged in the same sweep" "$FAKE_DIR/merged-9"
expect_none "and no inbox entry when the run finished cleanly" "$RUN/inbox/9.md"
expect "the Fix run counts toward the PR's limit" "$(sed -n 's/^bot_fix_runs=//p' "$RUN/pr/9")" 1

setup
export REPO_DIR="$FAKE_DIR/checkout"
git -C "$REPO_DIR" fetch -q "$SORIGIN" 2>/dev/null
add_pr 10 alice CLEAN APPROVED false feat-9; checks 10 fail
MQ_POLICY="$FAKE_DIR/policy.yml" "$FIX" --bot "$FAKE_DIR/none.md" t 10 >/dev/null 2>&1; rc=$?
expect "a bot Fix run refuses a PR whose author is not in bots.logins" "$rc" 4
expect_none "and no agent is started for it" "$FAKE_DIR/claude-count"
expect_has "the refusal is in the fix log" "$(cat "$RUN/fix.log")" "outcome=refused-author"
unset REPO_DIR

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
