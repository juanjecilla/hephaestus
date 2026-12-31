# shellcheck shell=bash
# SC2016: fixtures and hooks are written in single quotes on purpose. SC2034: the suites that source this read them.
# shellcheck disable=SC2016,SC2034
# The fixtures supervisor-test.sh and lane-test.sh share: a fake gh and claude on PATH, a profile, a Policy, a
# checkout with a bare origin, PR fixtures and a review history. Source it after setting HERE and MQ.
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()       { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has()   { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_lacks() { if ! grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' in: $2"; fi; }
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT
NOREPLY=1+bot@users.noreply.github.com

setup() {
  FAKE_DIR="$(mktemp -d)"; export FAKE_DIR; TMPS+=("$FAKE_DIR")
  mkdir -p "$FAKE_DIR/bin" "$FAKE_DIR/api" "$FAKE_DIR/profiles"
  ln -s "$HERE/fake-gh" "$FAKE_DIR/bin/gh"
  cp "$HERE/fake-claude" "$FAKE_DIR/bin/claude"; chmod +x "$FAKE_DIR/bin/claude"
  # A preflight stand-in: passes unless pf-fail-N holds the FAIL lines for N.
  printf '#!/bin/bash\nif [ -e "$FAKE_DIR/pf-fail-$1" ]; then cat "$FAKE_DIR/pf-fail-$1"; exit 1; fi\necho "PASS mergeable: ok"\n' >"$FAKE_DIR/bin/fake-preflight"
  chmod +x "$FAKE_DIR/bin/fake-preflight"
  printf 'REPO=o/r\nBASE_BRANCH=main\nMQ_COMMIT_EMAIL=%s\nBUILD_ALLOW="./gradlew:*"\n' "$NOREPLY" >"$FAKE_DIR/profiles/t.env"
  printf 'REPO=o/r\nBASE_BRANCH=main\n' >"$FAKE_DIR/profiles/t2.env"
  printf 'REPO=o/other\nBASE_BRANCH=main\n' >"$FAKE_DIR/profiles/t3.env"
  : >"$FAKE_DIR/policy.yml"
  export PATH="$FAKE_DIR/bin:$PATH" MQ_PROFILE_DIR="$FAKE_DIR/profiles" MQ_STATE_HOME="$FAKE_DIR/state" \
    MQ_CACHE_HOME="$FAKE_DIR/cache" MQ_POLICY="$FAKE_DIR/policy.yml" MQ_PROFILE=t PREFLIGHT="$FAKE_DIR/bin/fake-preflight" \
    QUEUE_NOTIFY_CMD='printf "%s\n" "$1" >>"$FAKE_DIR/notified"' SETTLE_WAIT=0 WINDOW=3600 MARGIN=0 POLL=0 \
    MQ_FIX_SYNC=1 MQ_FIX_WORKTREE_ROOT="$FAKE_DIR/wt" MQ_FIX_PASS_ENV="FAKE_DIR FAKE_CLAUDE_REPORT FAKE_CLAUDE_HOOK FAKE_CLAUDE_OUTCOME" \
    MQ_FIX_TIMEOUT=30 REQUEUE_TIMEOUT=5 DIR_LOCK_WAIT=2 RESOLVE_WAIT=300 REVIEW_TIMEOUT=5400
  unset FAKE_CLAUDE_REPORT FAKE_CLAUDE_HOOK FAKE_CLAUDE_OUTCOME
  RUNDIR="$FAKE_DIR/state/t/run"; mkdir -p "$RUNDIR/pr" "$RUNDIR/inbox" "$RUNDIR/notes" "$RUNDIR/briefs" "$FAKE_DIR/state/stamps"
  echo '{"nameWithOwner":"o/r","defaultBranchRef":{"name":"main"}}' >"$FAKE_DIR/repo.json"
  echo '[]' >"$FAKE_DIR/prs.json"
  # A checkout for Fix runs (REPO_DIR): a bare origin with main; prj pushes each PR's head branch to it.
  SORIGIN="$FAKE_DIR/origin.git"; git init -q --bare -b main "$SORIGIN"
  git clone -q "$SORIGIN" "$FAKE_DIR/checkout" 2>/dev/null
  ( cd "$FAKE_DIR/checkout" && git checkout -q -b main && echo x >README && git add README \
    && git -c user.email=base@x -c user.name=b commit -qm init && git push -q origin main ) 2>/dev/null
  export REPO_DIR="$FAKE_DIR/checkout"
}
# prj N [DRAFT] [DECISION] [AUTHOR] [CROSS] [BASE] [HEAD]: what `gh pr view N` sees, and N in the open list
prj() {
  jq -n --argjson n "$1" --argjson d "${2:-true}" --arg dec "${3:-}" --arg a "${4:-o}" --argjson x "${5:-false}" \
    --arg b "${6:-main}" --arg h "${7:-feat-$1}" --arg oid "${HEADOID:-0000000000000000000000000000000000000000}" \
    '{number:$n, isDraft:$d, reviewDecision:$dec, author:{login:$a}, isCrossRepository:$x,
      headRepositoryOwner:{login:(if $x then "forker" else "o" end)}, headRefName:$h, baseRefName:$b,
      headRefOid:$oid, state:"OPEN", mergeable:"MERGEABLE"}' >"$FAKE_DIR/pr-$1.json"
  [ -d "${SORIGIN:-}" ] && git -C "$FAKE_DIR/checkout" push -q origin "main:refs/heads/${7:-feat-$1}" 2>/dev/null
  jq --slurpfile p "$FAKE_DIR/pr-$1.json" '[.[]|select(.number != $p[0].number)] + [$p[0]|{number,headRefName,baseRefName,isDraft,headRefOid}]' \
    "$FAKE_DIR/prs.json" >"$FAKE_DIR/.prs" && mv "$FAKE_DIR/.prs" "$FAKE_DIR/prs.json"
}
green() { echo '[{"name":"build","bucket":"pass","required":true}]' >"$FAKE_DIR/checks-$1.json"; }
order() { printf '%s\n' "$@" >"$RUNDIR/order"; }
st() { sed -n "s/^$2=//p" "$RUNDIR/pr/$1" 2>/dev/null | tail -1; }
put() { mkdir -p "$RUNDIR/pr"; printf '%s=%s\n' "$2" "$3" >>"$RUNDIR/pr/$1"; }
sup() { "$MQ" supervisor t --once >/dev/null 2>&1; }
glog() { cat "$FAKE_DIR/log" 2>/dev/null; }
stamp_file() { echo "$FAKE_DIR/state/stamps/$(tr / _ <<<"${1:-o/r}")"; }
# Review history: rv ID RUN_ID STATE SUBMITTED [LOGIN]; cm ID REVIEW_ID PATH BODY [LOGIN] [REPLY_TO] [CREATED]
RV=(); CM=(); IS=()
hist_reset() { RV=(); CM=(); IS=(); }
rv() { RV+=("$(jq -n --argjson id "$1" --arg r "$2" --arg s "$3" --arg t "$4" --arg l "${5:-coderabbitai[bot]}" \
  '{id:$id, user:{login:$l}, state:$s, submitted_at:$t, commit_id:"c", body:(if $r == "" then "" else "Review\n- **Run ID**: `\($r)`\n" end)}')"); }
cm() { CM+=("$(jq -n --argjson id "$1" --argjson rid "$2" --arg p "$3" --arg b "$4" --arg l "${5:-coderabbitai[bot]}" \
  --arg rt "${6:-}" --arg c "${7:-2026-12-01T00:00:00Z}" \
  '{id:$id, pull_request_review_id:$rid, path:$p, line:3, body:$b, user:{login:$l}, updated_at:$c, created_at:$c,
    in_reply_to_id:(if $rt == "" then null else ($rt|tonumber) end)}')"); }
is() { IS+=("$(jq -n --argjson id "$1" --arg b "$2" --arg l "$3" --arg c "$4" '{id:$id, body:$b, user:{login:$l}, created_at:$c, updated_at:$c}')"); }
hist_write() { # N
  local a="$FAKE_DIR/api/repos_o_r"
  if [ "${#RV[@]}" -gt 0 ]; then printf '%s\n' "${RV[@]}" | jq -s . >"${a}_pulls_$1_reviews.json"; else echo '[]' >"${a}_pulls_$1_reviews.json"; fi
  if [ "${#CM[@]}" -gt 0 ]; then printf '%s\n' "${CM[@]}" | jq -s . >"${a}_pulls_$1_comments.json"; else echo '[]' >"${a}_pulls_$1_comments.json"; fi
  if [ "${#IS[@]}" -gt 0 ]; then printf '%s\n' "${IS[@]}" | jq -s . >"${a}_issues_$1_comments.json"; else echo '[]' >"${a}_issues_$1_comments.json"; fi
}
MAJ='<picture></picture> Major** · Potential issue'
MIN='<picture></picture> Minor** · Nit'
