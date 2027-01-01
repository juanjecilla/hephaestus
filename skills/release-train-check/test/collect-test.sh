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
trap 'rm -rf "${TMPS[@]}"' EXIT

# setup: a fake gh on PATH, and a clone of a bare origin that has the live release/hotfix heads
setup() {
  T="$(mktemp -d)"; TMPS+=("$T")
  FAKE_DIR="$T/fake"; export FAKE_DIR; mkdir -p "$FAKE_DIR/bin"
  ln -s "$HERE/fake-gh" "$FAKE_DIR/bin/gh"; export PATH="$FAKE_DIR/bin:$PATH"
  git init -q --bare "$T/origin.git"
  git init -q "$T/seed"
  git -C "$T/seed" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m seed
  for b in main develop release/1.7.0 hotfix/1.7.1 feat/x; do
    git -C "$T/seed" push -q "$T/origin.git" "HEAD:refs/heads/$b"
  done
  git clone -q "$T/origin.git" "$T/work" 2>/dev/null
  W="$T/work"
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

echo "collect.sh: the release run at position 7 is found with N=5"
setup
put run-release-rc.yml "$(run 101 feat/a)" "$(run 102 feat/a)" "$(run 103 feat/b)" "$(run 104 feat/b)" \
  "$(run 105 feat/c)" "$(run 106 feat/c)" "$(run 107 release/1.7.0 'Release 1.7.0 RC')"
out="$(collect 5)"
sec="$(section release-rc.yml "$out")"
expect_has "the release run behind six feature runs is found (filter before cap)" "$sec" "107 "
expect_not "the feature-branch runs are not listed" "$sec" "feat/"
expect "and exactly one row is printed" "$(grep -c . <<<"$sec")" "1"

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
expect_has "the release branch is queried as its own base" "$(cat "$FAKE_DIR/log")" "pr list --base release/1.7.0"
expect_has "and so is the hotfix branch" "$(cat "$FAKE_DIR/log")" "pr list --base hotfix/1.7.1"
sec="$(section "open PRs into release/* or hotfix/*" "$out")"
expect_has "a PR into each live base is listed" "$sec" "#41 release/1.7.0 Fix in release"
expect_has "the hotfix PR too" "$sec" "#42 hotfix/1.7.1 Hotfix in flight"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
