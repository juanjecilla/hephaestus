#!/bin/bash
# Tests for scripts/collect.sh, against a fake `gh` (test/fake-gh) and a local bare origin.
#   skills/release-train-check/test/collect-test.sh   (needs jq)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; X="$(dirname "$HERE")"
COLLECT="$X/scripts/collect.sh"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()     { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has() { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_not() { if ! grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' unexpectedly in: $2"; fi; }

TMPS=()
REAL_GIT="$(command -v git)"  # before any setup puts a shim on PATH
trap 'rm -rf "${TMPS[@]}"' EXIT

# setup: a fake gh on PATH, and a clone of a bare origin that has the live release/hotfix heads.
# Every branch has its own commit: main and develop share the seed (S), release/1.7.0 is R and
# hotfix/1.7.1 is H, both children of S. So a run on one branch's head never matches another's.
# RELEASE_SHA and HOTFIX_SHA are set for the tests that need the head commits.
setup() {
  T="$(mktemp -d)"; TMPS+=("$T")
  FAKE_DIR="$T/fake"; export FAKE_DIR; mkdir -p "$FAKE_DIR/bin"
  ln -s "$HERE/fake-gh" "$FAKE_DIR/bin/gh"; export PATH="$FAKE_DIR/bin:$PATH"
  git init -q --bare "$T/origin.git"
  git init -q "$T/seed"
  git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m seed
  S="$(git -C "$T/seed" rev-parse HEAD)"
  R="$(git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit-tree "$S^{tree}" -p "$S" -m release-head)"
  H="$(git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit-tree "$S^{tree}" -p "$S" -m hotfix-head)"
  RELEASE_SHA="$R"; HOTFIX_SHA="$H"; export RELEASE_SHA HOTFIX_SHA
  git -C "$T/seed" push -q "$T/origin.git" "$S:refs/heads/main" "$S:refs/heads/develop" "$S:refs/heads/feat/x"
  git -C "$T/seed" push -q "$T/origin.git" "$R:refs/heads/release/1.7.0"
  git -C "$T/seed" push -q "$T/origin.git" "$H:refs/heads/hotfix/1.7.1"
  git clone -q "$T/origin.git" "$T/work" 2>/dev/null
  W="$T/work"
  github_origin "$W" "$T/origin.git"
}
# github_origin DIR BARE: the clone's origin reads as a GitHub repository, and git is rewritten to the
# local bare repo, so the collector resolves one repository for git (via the rewrite) and for gh
github_origin() {
  git -C "$1" config "url.$2.insteadOf" "git@github.com:test/fixture.git"
  git -C "$1" config remote.origin.url "git@github.com:test/fixture.git"
}
# collect [N]: run collect.sh inside the clone; stdout only
collect() { (cd "$W" && bash "$COLLECT" "${1:-5}" 2>/dev/null); }
# put KEY JSON...: the answer for a query (KEY as in fake-gh's header, "/" written "_")
put() { local k="$1"; shift; printf '%s\n' "$@" | jq -sc . >"$FAKE_DIR/out-$k"; }
# fail KEY LINE...: the query fails with these stderr lines
fail() { local k="$1"; shift; printf '%s\n' "$@" >"$FAKE_DIR/fail-$k"; }
# run ID BRANCH [TITLE]: one workflow run as gh run list --json prints it
run() { jq -nc --argjson id "$1" --arg b "$2" --arg t "${3:-Release}" \
  '{databaseId:$id,createdAt:"2026-12-01T09:00:00Z",event:"push",headBranch:$b,status:"completed",conclusion:"success",displayTitle:$t}'; }
# pr NUMBER BASE TITLE: one open PR as gh pr list --json prints it
pr() { jq -nc --argjson n "$1" --arg b "$2" --arg t "$3" '{number:$n,baseRefName:$b,title:$t}'; }
# section HEADER OUTPUT: the lines under "## HEADER", up to the next section
section() { awk -v h="## $1" '$0 == h { f = 1; next } /^## / { f = 0 } f' <<<"$2"; }
# branch_block BRANCH SECTION: the "BRANCH sha" line of a CI block and the indented lines under it
branch_block() { awk -v b="$1" 'index($0, b " ") == 1 { f = 1; print; next } /^[^ ]/ { f = 0 } f' <<<"$2"; }

echo "collect.sh: the release run at position 7 is found with N=5"
setup
put run-release-rc.yml "$(run 101 feat/a)" "$(run 102 feat/a)" "$(run 103 feat/b)" "$(run 104 feat/b)" \
  "$(run 105 feat/c)" "$(run 106 feat/c)" "$(run 107 release/1.7.0 'Release 1.7.0 RC')"
out="$(collect 5)"
sec="$(section release-rc.yml "$out")"
expect_has "the release run behind six feature runs is found (filter before cap)" "$sec" "107 "
expect_not "the feature-branch runs are not listed" "$sec" "feat/"
expect "and exactly one row is printed" "$(grep -c . <<<"$sec")" "1"

echo "collect.sh: a full run window with fewer than N matching runs says INCOMPLETE"
setup
jq -nc '[range(200) | {databaseId: (. + 5000), createdAt: "2026-12-01T09:00:00Z", event: "push",
  headBranch: "feat/a", status: "completed", conclusion: "failure", displayTitle: "RC"}]' \
  >"$FAKE_DIR/out-run-release-rc.yml"
out="$(collect 5)"
expect "the empty match list is the incomplete note" "$(section release-rc.yml "$out")" \
  "(INCOMPLETE: run query for release-rc.yml read only the newest 200 results; older matches may exist)"
expect "a section that read everything has no note" "$(section release.yml "$out")" ""

echo "collect.sh: an unreadable run answer is UNAVAILABLE, not an empty section"
setup
echo 'not json' >"$FAKE_DIR/out-run-release-rc.yml"
out="$(collect 5)"
expect_has "the section says it could not read the answer" "$(section release-rc.yml "$out")" \
  "(UNAVAILABLE: run query for release-rc.yml (unreadable answer): jq: "
setup
echo '{"message": "rate limited"}' >"$FAKE_DIR/out-run-release-rc.yml"
out="$(collect 5)"
expect "an answer that is JSON but not a list is UNAVAILABLE too" "$(section release-rc.yml "$out")" \
  "(UNAVAILABLE: run query for release-rc.yml (unreadable answer): jq: error (at <stdin>:1): the answer is not a JSON list)"

echo "collect.sh: the N cap keeps the newest five matching runs and drops the rest"
setup
runs=()
for i in 1 2 3 4 5 6 7; do runs+=("$(run $((200 + i)) release/1.7.0)" "$(run $((300 + i)) feat/x)"); done
put run-release-rc.yml "${runs[@]}"
out="$(collect 5)"
sec="$(section release-rc.yml "$out")"
expect "exactly five matching runs are listed" "$(grep -c . <<<"$sec")" "5"
expect_has "the newest run is listed" "$sec" "201 "
expect_has "the fifth matching run is listed" "$sec" "205 "
expect_not "the sixth matching run is dropped" "$sec" "206 "
expect_not "and so is the seventh" "$sec" "207 "

echo "collect.sh: every gh query names the repository origin names"
setup
out="$(collect 5)"
expect_has "the repository is named on the first line" "$out" "# repository: test/fixture (origin)"
total="$(grep -c . "$FAKE_DIR/log")"
named="$(grep -c -- "--repo test/fixture" "$FAKE_DIR/log")"
expect "every gh call carries --repo test/fixture" "$named" "$total"
expect_has "the run query names it too" "$(cat "$FAKE_DIR/log")" "run list --repo test/fixture"

echo "collect.sh: an origin that is not a GitHub repository makes the gh queries UNAVAILABLE"
setup
git -C "$W" config remote.origin.url "$T/origin.git"
out="$(collect 5)"
expect_has "the repository line says so" "$out" "# repository: (UNAVAILABLE: origin is not a GitHub repository"
sec="$(section release-rc.yml "$out")"
expect "the gh query fails with that reason" "$sec" \
  "(UNAVAILABLE: run query for release-rc.yml: origin is not a GitHub repository)"

echo "collect.sh: the containment count reads main as origin has it, not a stale tracking ref"
setup
git -C "$W" config --replace-all remote.origin.fetch "+refs/heads/develop:refs/remotes/origin/develop"
git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m "main moves"
git -C "$T/seed" push -q "$T/origin.git" "HEAD:refs/heads/main"
out="$(collect 5)"
sec="$(section "main commits not in develop (want 0)" "$out")"
expect "the one commit main has and develop lacks is counted" "$sec" "1"

echo "collect.sh: a local branch named origin/main does not stand in for the tracking ref"
setup
git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m "main moves"
git -C "$T/seed" push -q "$T/origin.git" "HEAD:refs/heads/main"
git -C "$W" branch -q origin/main origin/develop
out="$(collect 5)"
expect "the count reads refs/remotes/origin/main, not refs/heads/origin/main" \
  "$(section "main commits not in develop (want 0)" "$out")" "1"

# git_shim OUTPUT STATUS: a git on PATH whose rev-parse --is-shallow-repository prints OUTPUT to
# stdout (or to stderr when STATUS is not 0) and exits STATUS; every other call is the real git.
# PATH keeps every earlier setup's bin dir, so the caller removes the shim once it has run.
git_shim() {
  local real="$REAL_GIT"
  cat >"$FAKE_DIR/bin/git" <<SHIM
#!/bin/bash
if [ "\${1:-}" = rev-parse ] && [ "\${2:-}" = --is-shallow-repository ]; then
  if [ "$2" = 0 ]; then echo "$1"; else echo "$1" >&2; fi
  exit $2
fi
exec "$real" "\$@"
SHIM
  chmod +x "$FAKE_DIR/bin/git"
}

echo "collect.sh: a failed shallow-clone check is UNAVAILABLE, not 'not shallow'"
setup
git_shim "fatal: not a git repository" 128
out="$(collect 5)"; rm -f "$FAKE_DIR/bin/git"
sec="$(section "main commits not in develop (want 0)" "$out")"
expect "the count is not checked, with the reason" "$sec" \
  "(UNAVAILABLE: shallow-clone check, containment not checked: fatal: not a git repository)"
setup
git_shim "--is-shallow-repository" 0
out="$(collect 5)"; rm -f "$FAKE_DIR/bin/git"
sec="$(section "main commits not in develop (want 0)" "$out")"
expect "an answer that is neither true nor false is not read as false" "$sec" \
  "(UNAVAILABLE: shallow-clone check, containment not checked)"

echo "collect.sh: a shallow clone reports the containment count as UNAVAILABLE"
setup
git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m "main moves"
git -C "$T/seed" push -q "$T/origin.git" "HEAD:refs/heads/main"
git clone -q --depth 1 --branch develop "file://$T/origin.git" "$T/shallow"
W="$T/shallow"
github_origin "$W" "$T/origin.git"
out="$(collect 5)"
sec="$(section "main commits not in develop (want 0)" "$out")"
expect_has "the count is reported as unavailable, with the reason" "$sec" \
  "(UNAVAILABLE: shallow clone, containment not checked"
expect "and no number is printed" "$(grep -cE '^[0-9]+$' <<<"$sec")" "0"

echo "collect.sh: a failed run query prints UNAVAILABLE with the first stderr line"
setup
fail run-release-rc.yml "error connecting to api.github.com" "retrying in 2s"
out="$(collect 5)"
sec="$(section release-rc.yml "$out")"
expect "the failure is reported with its first stderr line" "$sec" \
  "(UNAVAILABLE: run query for release-rc.yml: error connecting to api.github.com)"
expect_not "the second stderr line is not shown" "$out" "retrying in 2s"
expect_not "and it is not called a missing workflow" "$sec" "workflow not found"

echo "collect.sh: a failed release-blocker query is reported, not an empty section"
setup
fail issue-label-release-blocker "HTTP 502: bad gateway"
fail pr-label-release-blocker "HTTP 500: internal error"
out="$(collect 5)"
sec="$(section "open release-blocker issues/PRs" "$out")"
expect "the issue query failure is printed in place of rows" "$(head -n1 <<<"$sec")" \
  "(UNAVAILABLE: release-blocker issue query: HTTP 502: bad gateway)"
expect_has "and the PR query failure too" "$sec" "(UNAVAILABLE: release-blocker PR query: HTTP 500: internal error)"

echo "collect.sh: release-blocker lists past gh's default of 30 are read, and a full window says INCOMPLETE"
setup
jq -nc '[range(40) | {number: (. + 1), title: "blocker"}]' >"$FAKE_DIR/out-pr-label-release-blocker"
jq -nc '[range(1000) | {number: (. + 1), title: "blocker"}]' >"$FAKE_DIR/out-issue-label-release-blocker"
out="$(collect 5)"
sec="$(section "open release-blocker issues/PRs" "$out")"
expect "all 40 blocker PRs are listed" "$(grep -c '^pr #' <<<"$sec")" "40"
expect_not "and 40 is not a full window" "$sec" "release-blocker PR query read only"
expect_has "the full issue window says INCOMPLETE" "$sec" \
  "(INCOMPLETE: release-blocker issue query read only the newest 1000 results; older matches may exist)"

echo "collect.sh: a failed fetch skips the containment count"
setup
git -C "$W" remote set-url origin "$T/nowhere.git"
out="$(collect 5)"
sec="$(section "main commits not in develop (want 0)" "$out")"
expect_has "the count is reported as not checked" "$sec" "(UNAVAILABLE: fetch of main and develop, containment not checked"
expect "and no number is printed" "$(grep -cE '^[0-9]+$' <<<"$sec")" "0"

echo "collect.sh: 'workflow not found' only when gh says the workflow is missing"
setup
fail run-release-promote.yml "could not find any workflows named release-promote.yml"
out="$(collect 5)"
expect "a workflow gh reports as missing says so" "$(section release-promote.yml "$out")" "(workflow not found)"
setup
fail run-release-promote.yml "HTTP 500: internal error"
out="$(collect 5)"
expect "any other failure is not called a missing workflow" "$(section release-promote.yml "$out")" \
  "(UNAVAILABLE: run query for release-promote.yml: HTTP 500: internal error)"

echo "collect.sh: open PRs into release/hotfix are queried once per live base"
setup
put base-release_1.7.0 "$(pr 41 release/1.7.0 'Fix in release')"
put base-hotfix_1.7.1 "$(pr 42 hotfix/1.7.1 'Hotfix in flight')"
out="$(collect 5)"
expect_has "the release branch is queried as its own base" "$(cat "$FAKE_DIR/log")" "pr list --repo test/fixture --base release/1.7.0"
expect_has "and so is the hotfix branch" "$(cat "$FAKE_DIR/log")" "pr list --repo test/fixture --base hotfix/1.7.1"
sec="$(section "open PRs into release/* or hotfix/*" "$out")"
expect_has "a PR into each live base is listed" "$sec" "#41 release/1.7.0 Fix in release"
expect_has "the hotfix PR too" "$sec" "#42 hotfix/1.7.1 Hotfix in flight"
expect_not "a short list is not called incomplete" "$sec" "INCOMPLETE"

echo "collect.sh: a full window of PRs into a live base says INCOMPLETE"
setup
jq -nc '[range(1000) | {number: (. + 1), baseRefName: "release/1.7.0", title: "fix"}]' >"$FAKE_DIR/out-base-release_1.7.0"
out="$(collect 5)"
expect_has "the note names the base" "$(section "open PRs into release/* or hotfix/*" "$out")" \
  "(INCOMPLETE: PRs into release/1.7.0 read only the newest 1000 results; older matches may exist)"

echo "collect.sh: a branch that only ends in release/... is not a live release branch"
setup
git -C "$T/seed" push -q "$T/origin.git" "$S:refs/heads/feat/release/x" "$S:refs/heads/fix/hotfix/y"
out="$(collect 5)"
expect_not "no PR query for it" "$(cat "$FAKE_DIR/log")" "--base feat/release/x"
expect_not "and none for the hotfix look-alike" "$(cat "$FAKE_DIR/log")" "--base fix/hotfix/y"
expect_not "and no CI block" "$(section "live release branches: head vs CI" "$out")" "feat/release/x"
expect_has "the real release branch is still there" "$(section "live release branches: head vs CI" "$out")" "release/1.7.0 "

echo "collect.sh: the release issue list keeps six release issues, and a seventh or eighth is dropped"
setup
# eight release issues, plus one that is not a release: the cap of six applies to the release ones only
# the non-release issue is third, inside the first six: without the title filter it would push #6 out
put issue-search "$(jq -nc '{number:1,title:"Release 1.7.0 tracking",state:"OPEN"}')" \
  "$(jq -nc '{number:2,title:"Release 1.7.1 tracking",state:"OPEN"}')" \
  "$(jq -nc '{number:9,title:"Notes about the release process",state:"OPEN"}')" \
  "$(jq -nc '{number:3,title:"Release 1.6.0 tracking",state:"CLOSED"}')" \
  "$(jq -nc '{number:4,title:"Release 1.5.0 tracking",state:"CLOSED"}')" \
  "$(jq -nc '{number:5,title:"Release 1.4.0 tracking",state:"CLOSED"}')" \
  "$(jq -nc '{number:6,title:"Release 1.3.0 tracking",state:"CLOSED"}')" \
  "$(jq -nc '{number:7,title:"Release 1.2.0 tracking",state:"CLOSED"}')" \
  "$(jq -nc '{number:8,title:"Release 1.1.0 tracking",state:"CLOSED"}')"
out="$(collect 5)"
sec="$(section "release issues (state = in flight if open)" "$out")"
expect "exactly six release issues are listed" "$(grep -c '^#' <<<"$sec")" "6"
expect_has "the sixth release issue is listed" "$sec" "#6 CLOSED Release 1.3.0 tracking"
expect_not "the seventh is dropped" "$sec" "#7 "
expect_not "and so is the eighth" "$sec" "#8 "
expect_not "a non-release issue is never listed" "$sec" "#9 "
expect_not "a short result is not called incomplete" "$sec" "INCOMPLETE"
expect_has "the search asks for the newest first" "$(grep -- 'issue list .*--search' "$FAKE_DIR/log")" \
  "sort:created-desc"

echo "collect.sh: a release issue behind 100 non-release matches is still found"
setup
jq -nc '[range(100) | {number: (. + 1000), title: "Release process discussion", state: "OPEN"}]
  + [{number: 7, title: "Release 1.7.0 tracking", state: "OPEN"}]' >"$FAKE_DIR/out-issue-search"
out="$(collect 5)"
sec="$(section "release issues (state = in flight if open)" "$out")"
expect "the release issue at position 101 is listed" "$sec" "#7 OPEN Release 1.7.0 tracking"

echo "collect.sh: a full release-issue search window with fewer than six releases says INCOMPLETE"
setup
jq -nc '[range(1000) | {number: (. + 1000), title: "Release process discussion", state: "OPEN"}]
  + [{number: 7, title: "Release 1.7.0 tracking", state: "OPEN"}]' >"$FAKE_DIR/out-issue-search"
out="$(collect 5)"
sec="$(section "release issues (state = in flight if open)" "$out")"
expect "the section is the incomplete note, not an empty list" "$sec" \
  "(INCOMPLETE: release issue query read only the newest 1000 results; older matches may exist)"

echo "collect.sh: the back-merge PR query asks for three and lists no more"
setup
put pr-search \
  "$(jq -nc '{number:51,state:"MERGED",headRefName:"back-merge/1.7.0",mergedAt:"2026-12-01T09:00:00Z"}')" \
  "$(jq -nc '{number:52,state:"MERGED",headRefName:"back-merge/1.6.0",mergedAt:"2026-11-01T09:00:00Z"}')" \
  "$(jq -nc '{number:53,state:"MERGED",headRefName:"back-merge/1.5.0",mergedAt:"2026-10-01T09:00:00Z"}')" \
  "$(jq -nc '{number:54,state:"MERGED",headRefName:"back-merge/1.4.0",mergedAt:"2026-09-01T09:00:00Z"}')"
out="$(collect 5)"
sec="$(section "back-merge PRs (newest 3)" "$out")"
expect_has "the third back-merge PR is listed" "$sec" "#53 MERGED back-merge/1.5.0"
expect_not "the fourth is not" "$sec" "#54 "
expect "and exactly three rows are printed" "$(grep -c '^#' <<<"$sec")" "3"
expect_has "the newest three are asked for" "$(grep -- 'back-merge' "$FAKE_DIR/log")" "sort:created-desc"
expect_has "the releases header says it is the newest five" "$out" "## GitHub releases (newest 5)"

# ci_run ID SHA WORKFLOW CONCLUSION: one CI run as gh run list --branch --json prints it
ci_run() { jq -nc --argjson id "$1" --arg s "$2" --arg w "$3" --arg c "$4" \
  '{databaseId:$id,headSha:$s,status:"completed",conclusion:$c,workflowName:$w,createdAt:"2026-12-01T09:00:00Z"}'; }

echo "collect.sh: a failed CI run on the branch head is shown behind more than five newer runs"
setup
old_sha="0000000000000000000000000000000000000001"  # an older commit: no branch here has it
# eight runs of the release head, so a cap of five (or three, or one) would drop some of them; the
# failed one is seventh, beyond the fifth position. Older-commit and hotfix-head runs are interleaved.
put ci-release_1.7.0 \
  "$(ci_run 401 "$RELEASE_SHA" ci success)" "$(ci_run 402 "$RELEASE_SHA" lint success)" \
  "$(ci_run 403 "$RELEASE_SHA" codeql success)" "$(ci_run 404 "$RELEASE_SHA" release-tests success)" \
  "$(ci_run 405 "$old_sha" ci success)" "$(ci_run 406 "$RELEASE_SHA" lint success)" \
  "$(ci_run 407 "$RELEASE_SHA" release-tests failure)" "$(ci_run 408 "$HOTFIX_SHA" ci success)" \
  "$(ci_run 409 "$RELEASE_SHA" ci success)" "$(ci_run 410 "$RELEASE_SHA" codeql success)"
out="$(collect 5)"
sec="$(section "live release branches: head vs CI" "$out")"
blk="$(branch_block release/1.7.0 "$sec")"
expect_has "the failed head run is listed, with its workflow and conclusion" "$blk" "release-tests completed/failure (id 407)"
for id in 401 402 403 404 406 407 409 410; do
  expect_has "head run $id is listed, past the fifth position too" "$blk" "(id $id)"
done
expect "all eight runs of the head commit are listed" "$(grep -c '^  run@' <<<"$blk")" "8"
expect_not "a run of an older commit is not listed under the head" "$blk" "(id 405)"
expect_not "a run on another branch's head is not listed under this one" "$blk" "(id 408)"
expect_not "no cap reports a truncated list for a short history" "$sec" "only the newest"
expect "the hotfix branch keeps its own block line" \
  "$(grep -c '^hotfix/1.7.1 ' <<<"$sec")" "1"

echo "collect.sh: a head commit with no CI runs says so for that commit"
setup
# the runs here are on the main commit and the hotfix head: neither is the release head
put ci-release_1.7.0 "$(ci_run 411 "$(git -C "$T/origin.git" rev-parse refs/heads/main)" ci success)" \
  "$(ci_run 412 "$HOTFIX_SHA" ci success)" "$(ci_run 413 "$(git -C "$T/origin.git" rev-parse refs/heads/main)" lint success)"
out="$(collect 5)"
sec="$(section "live release branches: head vs CI" "$out")"
blk="$(branch_block release/1.7.0 "$sec")"
expect_has "the empty result names the release head commit" "$blk" "no CI runs for commit ${RELEASE_SHA:0:8} on this branch"
expect_not "no run of another commit is listed under the release head" "$blk" "(id 411)"
expect_not "and neither is the hotfix head's run" "$blk" "(id 412)"
expect_not "and neither is the second main run" "$blk" "(id 413)"

echo "collect.sh: an unreadable CI answer is UNAVAILABLE, not 'no CI runs'"
setup
echo 'not json' >"$FAKE_DIR/out-ci-release_1.7.0"
out="$(collect 5)"
blk="$(branch_block release/1.7.0 "$(section "live release branches: head vs CI" "$out")")"
expect_has "the block says it could not read the answer" "$blk" "(UNAVAILABLE: CI query for release/1.7.0 (unreadable answer)"
expect_not "and does not claim the head has no runs" "$blk" "no CI runs"

echo "collect.sh: a branch whose CI window is full says it was read only up to the limit"
setup
# exactly the window size (CI_FETCH = 200) of runs on an older commit: the note must appear
full=()
for i in $(seq 1 200); do full+=("$(ci_run $((1000 + i)) "$old_sha" ci success)"); done
put ci-release_1.7.0 "${full[@]}"
out="$(collect 5)"
sec="$(section "live release branches: head vs CI" "$out")"
blk="$(branch_block release/1.7.0 "$sec")"
expect_has "a full window is disclosed" "$blk" "(only the newest 200 runs of this branch were read)"
expect_has "and the head commit, absent from the window, is reported as having no runs" "$blk" "no CI runs for commit ${RELEASE_SHA:0:8}"

echo "collect.sh: an origin URL with userinfo never reaches any output"
setup
git -C "$W" config remote.origin.url "https://deploy:s3cr3t-tok@127.0.0.1:9/nowhere.git"
out="$(cd "$W" && GIT_TERMINAL_PROMPT=0 bash "$COLLECT" 5 2>&1)"
expect_has "the repository line says it is not GitHub, with no URL" "$out" "# repository: (UNAVAILABLE: origin is not a GitHub repository)"
expect_not "the token is not printed" "$out" "s3cr3t-tok"
expect_not "the user name is not printed" "$out" "deploy:"
expect_has "the failed fetch still says so" "$out" "(UNAVAILABLE: fetch of main and develop"

echo "collect.sh: a git or gh error line carrying a credential URL is scrubbed"
setup
url="https://deploy:s3cr3t-tok@github.com/test/fixture.git"
git -C "$W" config "url.$T/origin.git.insteadOf" "$url"
git -C "$W" config remote.origin.url "$url"
fail run-release-rc.yml "fatal: unable to access '$url/': HTTP 502"
out="$(collect 5)"
expect_not "the token never appears in any line" "$out" "s3cr3t-tok"
expect "the error line is printed with the userinfo removed" "$(section release-rc.yml "$out")" \
  "(UNAVAILABLE: run query for release-rc.yml: fatal: unable to access 'https://github.com/test/fixture.git/': HTTP 502)"

echo "collect.sh: the audit fetch imports no new remote tag and leaves FETCH_HEAD as it was"
setup
git -C "$W" fetch -q origin refs/heads/feat/x   # the clone's FETCH_HEAD now names feat/x
FH="$(git -C "$W" rev-parse --absolute-git-dir)/FETCH_HEAD"
fh_before="$(cat "$FH")"
git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m "main moves"
git -C "$T/seed" push -q "$T/origin.git" "HEAD:refs/heads/main"
git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid tag -a v9.9.9 -m "new tag" HEAD
git -C "$T/seed" push -q "$T/origin.git" "refs/tags/v9.9.9"
out="$(collect 5)"
expect "the audit still fetches main (the count sees the new commit)" \
  "$(section "main commits not in develop (want 0)" "$out")" "1"
expect "a tag the remote created is not imported into the clone" "$(git -C "$W" tag -l v9.9.9)" ""
expect "FETCH_HEAD is unchanged by the audit" "$(cat "$FH")" "$fh_before"

echo "collect.sh: a git that cannot fetch without writing FETCH_HEAD is UNAVAILABLE, not clean"
setup
cat >"$FAKE_DIR/bin/git" <<SHIM
#!/bin/bash
if [ "\${1:-}" = fetch ] && [ "\${2:-}" = -h ]; then echo "    --[no-]tags"; exit 129; fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$FAKE_DIR/bin/git"
out="$(collect 5)"
expect_has "the count says the fetch could not run without FETCH_HEAD" \
  "$(section "main commits not in develop (want 0)" "$out")" "(UNAVAILABLE: this git cannot fetch without writing FETCH_HEAD"
expect_not "and it prints no count" "$(section "main commits not in develop (want 0)" "$out")" "0"
rm -f "$FAKE_DIR/bin/git"   # PATH keeps this setup's bin dir for the tests after it: the shim must go

echo "collect.sh: the release run past gh's default of 20 runs is found, so the workflow query sets a limit"
setup
rows=()
for i in $(seq 1 21); do rows+=("$(run $((300 + i)) feat/a)"); done
rows+=("$(run 399 release/1.7.0 'Release 1.7.0 RC')")   # the 22nd run: beyond gh's default of 20
put run-release-rc.yml "${rows[@]}"
out="$(collect 5)"
expect_has "the run at position 22 is listed" "$(section release-rc.yml "$out")" "399 "

echo "collect.sh: every gh list query names an explicit --limit"
setup
collect 5 >/dev/null
calls="$(grep -E '^(run|issue|pr|release) list' "$FAKE_DIR/log")"
if [ -n "$calls" ]; then ok "the list queries were made"; else bad "no list query was logged"; fi
expect "every list query carries --limit" "$(grep -vc -- '--limit' <<<"$calls")" "0"

echo "fake-gh: with no --limit it answers gh's real defaults (run list 20, issue and pr list 30)"
setup
jq -nc '[range(25) | {databaseId: (. + 1), headBranch: "feat/a"}]' >"$FAKE_DIR/out-run-w"
jq -nc '[range(35) | {number: (. + 1), title: "t", state: "OPEN"}]' >"$FAKE_DIR/out-issue-label-l"
jq -nc '[range(35) | {number: (. + 1), title: "t", baseRefName: "main"}]' >"$FAKE_DIR/out-pr-label-l"
expect "run list without --limit gives 20" "$("$HERE/fake-gh" run list --workflow w --json databaseId | jq length)" "20"
expect "issue list without --limit gives 30" "$("$HERE/fake-gh" issue list --label l --json number | jq length)" "30"
expect "pr list without --limit gives 30" "$("$HERE/fake-gh" pr list --label l --json number | jq length)" "30"
expect "an explicit --limit is still honoured" "$("$HERE/fake-gh" pr list --label l --limit 35 --json number | jq length)" "35"

echo "fake-gh: --json answers only the named fields, and rejects a field gh does not list for the command"
setup
put pr-label-l "$(pr 7 main 'x')"
expect "the object holds exactly the named fields" \
  "$("$HERE/fake-gh" pr list --label l --json number,headRefName | jq -c '.[0] | keys')" '["headRefName","number"]'
"$HERE/fake-gh" run list --workflow w --json databaseId,headRefName >/dev/null 2>&1
expect "a run list asked for headRefName (a pr field) exits 1" "$?" "1"

echo "collect.sh: a clean run asks only for fields gh lists, so no query is UNAVAILABLE"
setup
out="$(collect 5)"
expect_not "no query fails on its field names or arguments" "$out" "(UNAVAILABLE: "

echo "SKILL.md: every gh command it shows names the repository"
# read the file first: a failed read must fail here, not count as "no line lacks --repo"
if skill="$(cat "$X/SKILL.md")" && [ -n "$skill" ]; then
  ok "SKILL.md is read"
  gh_lines="$(grep -E 'gh (run|issue|pr|release|api) ' <<<"$skill")"
  if [ -n "$gh_lines" ]; then ok "it shows gh commands"; else bad "no gh command found in SKILL.md"; fi
  expect "no gh run, issue, pr, release or api line lacks --repo" "$(grep -vc -- '--repo' <<<"$gh_lines")" "0"
  expect_has "the containment count uses fully qualified refs" "$skill" \
    "git rev-list --count refs/remotes/origin/develop..refs/remotes/origin/main"
  expect_not "and never the short names" "$skill" "origin/develop..origin/main"
  expect_has "the crash query narrows to the RC's new unresolved issues" "$skill" \
    "--query 'is:unresolved firstRelease:<rc-release>'"
else
  bad "SKILL.md could not be read"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
