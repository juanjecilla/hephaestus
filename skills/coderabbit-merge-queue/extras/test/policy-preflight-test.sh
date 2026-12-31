#!/bin/bash
# SC2016: the fixtures are written in single quotes on purpose.
# shellcheck disable=SC2016
# Tests for bin/mqpolicy, bin/preflight and nextpr.sh's MQ_PREFLIGHT hook, against the fake `gh` and a tiny git
# repo. Run by queue-test.sh; runs alone too:
#   extras/test/policy-preflight-test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; X="$(dirname "$HERE")"; SKILL="$(dirname "$X")"
MQP="$SKILL/bin/mqpolicy"; PF="$SKILL/bin/preflight"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset MQ_POLICY MQ_PREFLIGHT PREFLIGHT PREREVIEW PREFLIGHT_GIT_DIR REPO_DIR
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()       { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has()   { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_lacks() { if ! grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' in: $2"; fi; }
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT
tmp() { local t; t="$(mktemp)"; TMPS+=("$t"); printf '%s' "$t"; }

echo "mqpolicy"
P="$(tmp)"
cat >"$P" <<'Y'
# top comment
required_checks: [build, "unit tests"]   # trailing comment
round_cap: 10
name: 'it''s #not a comment'
bots:
  merge_when_green: true
reviewers:
  sourcery: false
size_warn:
  files: 8
  areas:
    - "app/*"
    - lib/*
empty: []
preflight:
  checks:
    - name: shell-tooling
    - name: lint
      cmd: "shellcheck -x \"$@\""
      paths: ["*.sh", "bin/*"]
Y
expect "get prints an integer" "$("$MQP" --file "$P" get round_cap)" "10"
expect "get walks a dotted path" "$("$MQP" --file "$P" get size_warn.files)" "8"
expect "a boolean prints as true" "$("$MQP" --file "$P" get bots.merge_when_green)" "true"
expect "false is a value, not a missing key" "$("$MQP" --file "$P" get reviewers.sourcery --default x)" "false"
expect "a quote keeps its # and its doubled quote" "$("$MQP" --file "$P" get name)" "it's #not a comment"
expect "list prints a flow list one per line, trailing comment dropped" "$("$MQP" --file "$P" list required_checks)" "build
unit tests"
expect "list prints a block list" "$("$MQP" --file "$P" list size_warn.areas)" "app/*
lib/*"
expect "list prints maps as compact JSON" "$("$MQP" --file "$P" list preflight.checks | tail -1)" '{"name":"lint","cmd":"shellcheck -x \"$@\"","paths":["*.sh","bin/*"]}'
expect "an empty list prints nothing" "$("$MQP" --file "$P" list empty)" ""
"$MQP" --file "$P" get nope >/dev/null 2>&1; expect "a missing key with no default exits 1" "$?" "1"
expect "a missing key takes --default" "$("$MQP" --file "$P" get nope --default 5)" "5"
expect "a path through a scalar is missing" "$("$MQP" --file "$P" get round_cap.x --default d)" "d"
expect "a missing file reads as an empty Policy" "$("$MQP" --file /nonexistent/x.yml get round_cap --default 10)" "10"
expect "MQ_POLICY names the file" "$(MQ_POLICY="$P" "$MQP" get size_warn.files)" "8"
D="$(mktemp -d)"; TMPS+=("$D"); (cd "$D" && git init -q . && mkdir .merge-queue && printf 'round_cap: 6\n' >.merge-queue/config.yml)
expect "with neither, the cwd's repository holds it" "$(cd "$D" && "$MQP" get round_cap)" "6"
for bad in $'a: |\n  text' $'a: &x 1' $'a: {b: 1}' $'a: 1\na: 2' $'a:\n\t- x' $'- a\n- b' $'a: "open'; do
  printf '%s\n' "$bad" >"$P"
  "$MQP" --file "$P" json >/dev/null 2>&1; rc=$?
  expect "outside the subset is refused, not guessed: $(head -1 <<<"$bad" | tr '\t' ' ')" "$rc" "2"
done
printf 'a:\n  - x: 1\n    y: [1, 2]\n  - z\nb:\n- c\n' >"$P"
expect "list items that are maps, scalars, and a list at the key's own indent" "$("$MQP" --file "$P" json)" '{"a":[{"x":1,"y":[1,2]},"z"],"b":["c"]}'

echo "preflight"
setup() {
  FAKE_DIR="$(mktemp -d)"; export FAKE_DIR; TMPS+=("$FAKE_DIR")
  mkdir -p "$FAKE_DIR/bin" "$FAKE_DIR/api"; ln -s "$HERE/fake-gh" "$FAKE_DIR/bin/gh"
  export PATH="$FAKE_DIR/bin:$PATH" REPO=o/r PREFLIGHT_FETCH=0
  echo '{"nameWithOwner":"o/r","defaultBranchRef":{"name":"main"}}' >"$FAKE_DIR/repo.json"
  echo '[{"name":"build","bucket":"pass","required":true}]' >"$FAKE_DIR/checks-1.json"
  echo '[{"filename":"src/a.kt"}]' >"$FAKE_DIR/api/repos_o_r_pulls_1_files.json"
  # A checkout with base `main` and the PR's head, so prereview has a diff.
  G="$(mktemp -d)"; TMPS+=("$G")
  (cd "$G" && git init -q -b main . && git commit -q --allow-empty -m init && git checkout -q -b pr \
    && printf 'fun a() = 1\n' >a.kt && git add a.kt && git commit -q -m "add a.kt")
  export PREFLIGHT_GIT_DIR="$G"
  prj 1 "$(git -C "$G" rev-parse HEAD)" main "Refs #5"
}
prj() { # N OID BASE BODY [MERGEABLE] [DRAFT]
  jq -n --arg o "$2" --arg b "$3" --arg body "$4" --arg m "${5:-MERGEABLE}" --argjson d "${6:-true}" \
    '{mergeable:$m, baseRefName:$b, headRefOid:$o, body:$body, author:{login:"dev"}, isDraft:$d}' >"$FAKE_DIR/pr-$1.json"
}
# base_file PATH TEXT: what the contents API returns for PATH on the PR's base (main)
base_file() { jq -n --arg c "$(printf '%s' "$2" | base64)" '{content:$c}' >"$FAKE_DIR/api/repos_o_r_contents_$(tr / _ <<<"$1")?ref=main.json"; }
pf() { "$PF" "$@" 2>&1; }

setup
out="$(pf 1)"; rc=$?
expect "a clean PR exits 0" "$rc" "0"
expect_has "and every line has the PASS|WARN|FAIL check: text shape" "$(grep -cvE '^(PASS|WARN|FAIL) [a-z-]+: ' <<<"$out")" "0"
expect_has "it reports mergeable" "$out" "PASS mergeable: no conflict with main"
expect_has "and runs prereview on the PR's diff" "$out" "PASS prereview: shell-tooling: ok"
expect_has "a PR template-less base passes the template check" "$out" "PASS template: no PR template on main"
expect_has "Refs passes the links check" "$out" "PASS links: Refs #5"

setup; prj 1 "$(git -C "$G" rev-parse HEAD)" main "" CONFLICTING
out="$(pf 1)"; rc=$?
expect_has "a conflicting PR fails" "$out" "FAIL mergeable: merge conflict with base"
expect "with exit 1" "$rc" "1"
expect_has "no Closes or Refs warns" "$out" "WARN links: no Closes #N or Refs #N"

setup; echo '[{"name":"build","bucket":"fail","required":true}]' >"$FAKE_DIR/checks-1.json"
expect_has "a failing required check is CI failing before review" "$(pf 1)" "FAIL required-checks: CI failing before review (build)"
setup; echo '[]' >"$FAKE_DIR/checks-1.json"
expect_has "no required checks at all is an answer" "$(pf 1)" "PASS required-checks: green or none required"
setup; echo 1 >"$FAKE_DIR/flaky-checks-1"
expect_has "a failed read of the checks is never a pass" "$(pf 1)" "FAIL github: gh pr checks 1 did not answer"

setup
echo '[{"id":1,"user":{"login":"coderabbitai[bot]"},"in_reply_to_id":null,"pull_request_review_id":10,"body":"x"}]' >"$FAKE_DIR/api/repos_o_r_pulls_1_comments.json"
expect_has "an unanswered root CodeRabbit comment fails" "$(pf 1)" "FAIL threads: 1 root CodeRabbit comments have no reply"
echo '[{"id":1,"user":{"login":"coderabbitai[bot]"},"in_reply_to_id":null,"pull_request_review_id":10,"body":"x"},{"id":2,"user":{"login":"dev"},"in_reply_to_id":1,"body":"fixed"}]' >"$FAKE_DIR/api/repos_o_r_pulls_1_comments.json"
expect_has "an answered one passes" "$(pf 1)" "PASS threads:"

setup; base_file .github/pull_request_template.md $'## What\n\n## Why\n\n## Tests\n'
prj 1 "$(git -C "$G" rev-parse HEAD)" main $'## What\nx\n## Tests\ny\nRefs #5'
expect_has "a body missing a template heading fails, naming it" "$(pf 1)" "FAIL template: the body lacks the template's headings: ## Why"
prj 1 "$(git -C "$G" rev-parse HEAD)" main $'## What\r\nx\r\n## Why\r\n## Tests  \r\nRefs #5'
expect_has "every heading present passes (CRLF and trailing blanks too)" "$(pf 1)" "PASS template: every template heading is in the body"

setup; prj 1 "$(git -C "$G" rev-parse HEAD)" develop "Closes #7"
expect_has "Closes on a PR into a non-default base warns" "$(pf 1)" "WARN links: Closes #7 on a PR into develop"
setup; prj 1 "$(git -C "$G" rev-parse HEAD)" main "Fixes #7"
expect_has "Fixes on a PR into the default branch passes with the reminder" "$(pf 1)" "PASS links: Closes #7: the PR must deliver all of it"

setup
jq -n '[range(0;9) | {filename: "app/f\(.).kt"}] + [{filename:"docs/a.md"},{filename:"README.md"},{filename:"lib/x.kt"},{filename:".github/workflows/ci.yml"}]' >"$FAKE_DIR/api/repos_o_r_pulls_1_files.json"
base_file .merge-queue/config.yml $'size_warn:\n  files: 8\n  areas: ["app/*", "lib/*"]\nprotected_paths: [".github/*"]\nallow_logins: [dev]\n'
out="$(pf 1)"; rc=$?
expect_has "over size_warn.files non-doc files warns" "$out" "WARN size: 11 non-doc files (over 8)"
expect_has "more than one area warns" "$out" "WARN size: touches 2 areas (app/*, lib/*)"
expect_has "a protected path warns" "$out" "WARN protected: touches protected paths (.github/workflows/ci.yml)"
expect_has "an allowed author passes" "$out" "PASS author: dev is allowed"
expect "warnings alone exit 0" "$rc" "0"
expect_has "the files are read with --paginate" "$(cat "$FAKE_DIR/log")" "api repos/o/r/pulls/1/files --paginate"

setup; base_file .merge-queue/config.yml $'allow_logins: [someone]\nrequired_checks: [lint]\n'
out="$(pf 1)"
expect_has "the base's Policy is read: an author not allowed fails" "$out" "FAIL author: dev is not in the Policy's allow_logins"
expect_has "a Policy check that is missing warns" "$out" "WARN policy-checks: lint: missing"
mkdir -p "$G/.merge-queue"; printf 'allow_logins: []\n' >"$G/.merge-queue/config.yml"
(cd "$G" && git add -A && git commit -q -m "loosen")
prj 1 "$(git -C "$G" rev-parse HEAD)" main "Refs #5"
expect_has "the PR's own Policy cannot loosen the gate" "$(pf 1)" "FAIL author: dev is not in the Policy's allow_logins"
P2="$(tmp)"; printf 'required_checks: [build]\n' >"$P2"
expect_has "MQ_POLICY replaces the base's Policy" "$(MQ_POLICY="$P2" pf 1)" "PASS policy-checks: build"

setup; (cd "$G" && printf '#!/bin/bash\ngit diff --name-only main\n' >t.sh && git add t.sh && git commit -q -m t)
prj 1 "$(git -C "$G" rev-parse HEAD)" main "Refs #5"
out="$(pf 1)"; rc=$?
expect_has "a prereview finding is a preflight FAIL" "$out" "FAIL prereview: t.sh:2 shell-tooling: git path listing without -z"
expect "and fails the gate" "$rc" "1"
expect_lacks "the read-only gate drafts nothing without --draft-on-fail" "$(cat "$FAKE_DIR/log")" "pr ready"
prj 1 "$(git -C "$G" rev-parse HEAD)" main "Refs #5" MERGEABLE false
expect_has "--draft-on-fail drafts a ready PR that fails" "$(pf --draft-on-fail 1)" "INFO drafted: 1 failed preflight"
expect_has "with gh pr ready --undo" "$(cat "$FAKE_DIR/log")" "pr ready 1 -R o/r --undo"

setup; unset PREFLIGHT_GIT_DIR
expect_has "with no PREFLIGHT_GIT_DIR, the Profile's REPO_DIR is the checkout" "$(cd / && REPO_DIR="$G" pf 1)" "PASS prereview: shell-tooling: ok"
setup; export PREFLIGHT_GIT_DIR=/
expect_has "no checkout skips prereview with a WARN, not a FAIL" "$(pf 1)" "WARN prereview: skipped: / is not a git checkout"
setup; prj 1 0123456789abcdef0123456789abcdef01234567 main "Refs #5"
expect_has "a head not in the checkout skips prereview" "$(pf 1)" "WARN prereview: skipped: head 0123456789abcdef0123456789abcdef01234567 is not in"
setup; touch "$FAKE_DIR/fail-view"
out="$(pf 1)"; rc=$?
expect_has "a PR GitHub will not show fails at once" "$out" "FAIL github: gh pr view 1 did not answer"
expect "with exit 1" "$rc" "1"

echo "nextpr.sh MQ_PREFLIGHT"
# nextpr.sh's own setup: no window, approved after the request, green checks.
nsetup() {
  setup
  export POLL=0 RESOLVE_WAIT=0 SETTLE_WAIT=0 REVIEW_WAIT=2 CHECKS_TIMEOUT=60 MARGIN=0 RATE_MARGIN=0 MERGEABLE_POLL=0 STAMP="$FAKE_DIR/stamp"
  jq '. + {reviews:[{author:{login:"coderabbitai"},submittedAt:"2099-01-01T00:00:00Z",state:"APPROVED",commit:{oid:.headRefOid}}], comments:[], reviewDecision:"APPROVED"}' \
    "$FAKE_DIR/pr-1.json" >"$FAKE_DIR/t" && mv "$FAKE_DIR/t" "$FAKE_DIR/pr-1.json"
}
nsetup
out="$("$X/nextpr.sh" 1 0 2>&1)"
expect_lacks "MQ_PREFLIGHT unset: no preflight runs" "$out" "preflight"
nsetup; base_file .github/pull_request_template.md $'## Why\n'
out="$(MQ_PREFLIGHT=1 "$X/nextpr.sh" 1 0 2>&1)"
expect_has "MQ_PREFLIGHT=1 and a FAIL stop before the review, naming the first FAIL" "$out" "STOP 1: preflight failed: template: the body lacks the template's headings: ## Why (no review spent)"
expect_lacks "and no review is asked for" "$(cat "$FAKE_DIR/log")" "pr comment 1"
expect_lacks "and the PR is not marked ready" "$(cat "$FAKE_DIR/log")" "pr ready 1 --repo"
expect_has "the preflight lines are logged" "$out" "preflight PASS mergeable:"
nsetup
out="$(MQ_PREFLIGHT=1 "$X/nextpr.sh" 1 0 2>&1)"
expect_has "a passing preflight goes on to the review and the merge" "$out" "merged 1"
nsetup
out="$(MQ_PREFLIGHT=1 PREFLIGHT=/nonexistent/preflight "$X/nextpr.sh" 1 0 2>&1)"
expect "a missing preflight stops, spending nothing" "$out" "STOP 1: preflight missing at /nonexistent/preflight (no review spent)"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
