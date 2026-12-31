#!/bin/bash
# Tests for bin/prereview: each check against a tiny git repo made in a temp directory, once with a diff it must
# flag and once with one it must pass.
#   test/prereview-test.sh        (needs git, python3, jq)
# SC2016: backticks in the fixtures are text, not command substitutions.
# shellcheck disable=SC2016
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; PRE="$HERE/../bin/prereview"
export MQPOLICY="$HERE/../../coderabbit-merge-queue/bin/mqpolicy"
# The user's own git config (signing, hooks, templates) must not reach the fixtures.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset MQ_POLICY PRBODY_FILE
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()      { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
expect_lacks() { if ! grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' in: $2"; fi; }
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT

# repo: a fresh repo with one commit on main, then a branch `pr` checked out. Files are written with put.
repo() {
  R="$(mktemp -d)"; TMPS+=("$R"); cd "$R" || exit 1
  git init -q -b main . && git commit -q --allow-empty -m init
}
put() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" >"$1"; }
commit() { git add -A && git commit -q -m "${1:-change}"; }
branch() { git checkout -q -b pr; }
run() { "$PRE" "$@" main 2>&1; }
rc() { "$PRE" "$@" main >/dev/null 2>&1; echo $?; }

echo "shell-tooling"
repo; put a.sh $'#!/bin/bash\necho old\nfiles=$(git diff --name-only HEAD) || true\n'; commit; branch # prereview: ok, fixture text
put a.sh $'#!/bin/bash\necho old\nfiles=$(git diff --name-only HEAD) || true\nx=$(git diff --name-only main)\ngh api repos/o/r/pulls/1/comments --jq .\nv=$(cat f 2>/dev/null || true)\n' # prereview: ok, fixture text
commit
out="$(run --checks shell-tooling)"
expect_has "a new git --name-only without -z fails, at its line" "$out" "FAIL a.sh:4 shell-tooling: git path listing without -z"
expect_has "a gh api list call without --paginate fails" "$out" "FAIL a.sh:5 shell-tooling: gh api list endpoint without --paginate"
expect_has "a read ending in || true fails" "$out" "FAIL a.sh:6 shell-tooling: a read ending in || true"
expect_lacks "an old line in a touched file is not judged" "$out" "a.sh:3 "
expect "and the exit is 1" "$(rc --checks shell-tooling)" "1"
repo; branch; put r.sh $'#!/bin/bash\nread -r x <f || true\necho "a read ending in || true is fine in a string"\n'; commit
out="$(run --checks shell-tooling)"
expect_has "read as a command, swallowed, fails" "$out" "FAIL r.sh:2 shell-tooling: a read ending"
expect_lacks "the word read inside a string does not" "$out" "r.sh:3"

repo; branch
put b.sh $'#!/bin/bash\nx=$(git diff -z --name-only main)\ngh api repos/o/r/pulls/1/comments --paginate --jq .\ngh api repos/o/r/issues/1/comments -f body=hi\nv=$(cat f) || exit 1\ny=$(git ls-files) # prereview: ok, names are fixed\n'
put tool $'#!/usr/bin/env bash\ngit ls-files\n'
commit
out="$(run --checks shell-tooling)"
expect_lacks "-z, --paginate, a write call, a propagated failure and a marked line all pass" "$out" "b.sh"
expect_has "a shebang makes an extensionless file shell" "$out" "FAIL tool:2 shell-tooling: git path listing without -z"

repo; branch; put c.sh $'#!/bin/bash\nx=$(git diff -z --name-only main)\n'; commit
expect "a clean shell diff exits 0" "$(rc --checks shell-tooling)" "0"
expect_has "and says so" "$(run --checks shell-tooling)" "PASS -:0 shell-tooling: ok"

echo "key-parity"
repo
put res/values/strings.xml $'<resources>\n  <string name="a">A</string>\n</resources>\n'
put res/values-es/strings.xml $'<resources>\n  <string name="a">A</string>\n</resources>\n'
commit; branch
put res/values/strings.xml $'<resources>\n  <string name="a">A</string>\n  <string name="b">B</string>\n  <plurals name="p"><item quantity="one">x</item></plurals>\n</resources>\n'
commit
out="$(run --checks key-parity)"
expect_has "a string added to one locale only fails, on the other" "$out" "FAIL res/values-es/strings.xml:0 key-parity: key 'b' is missing (present in res/values/strings.xml:3)"
expect_has "plurals count too" "$out" "key 'p' is missing"
put res/values-es/strings.xml $'<resources>\n  <string name="a">A</string>\n  <string name="b">B</string>\n  <plurals name="p"><item quantity="one">x</item></plurals>\n</resources>\n'
commit
expect "both locales with the same keys pass" "$(rc --checks key-parity)" "0"

repo
put web/i18n/en.ts $'export const en = {\n  nav: {\n    home: "Home",\n  },\n  title: "T",\n};\n'
put web/i18n/es.ts $'export const es = {\n  nav: {\n    home: "Inicio",\n  },\n  title: "T",\n};\n'
commit; branch
put web/i18n/en.ts $'export const en = {\n  nav: {\n    home: "Home",\n    about: "About",\n  },\n  title: "T",\n};\n'
commit
expect_has "a nested i18n key added to en.ts only fails" "$(run --checks key-parity)" "FAIL web/i18n/es.ts:0 key-parity: key 'nav.about' is missing (present in web/i18n/en.ts:4)"
put web/i18n/es.ts $'export const es = {\n  nav: {\n    home: "Inicio",\n    about: "Acerca",\n  },\n  title: "T",\n};\n'
commit
expect "the same nested keys in both pass" "$(rc --checks key-parity)" "0"

echo "store-parity"
POL="$(mktemp)"; TMPS+=("$POL")
cat >"$POL" <<'Y'
preflight:
  checks:
    - name: store-parity
  parity_groups:
    - name: listing
      files: ["store/en/full.txt", "store/es/full.txt"]
      max_chars: 10
Y
repo; put store/en/full.txt "short"; put store/es/full.txt "corto"; commit; branch
put store/en/full.txt "shorter"; commit
out="$(MQ_POLICY="$POL" run)"
expect_has "one listing changed without the other fails, on the other" "$out" "FAIL store/es/full.txt:0 store-parity: listing: store/en/full.txt changed but this file did not"
put store/es/full.txt "más cortos"; commit
expect "both changed, within the limit in characters (not bytes), passes" "$(MQ_POLICY="$POL" rc)" "0"
put store/es/full.txt "mucho más largo"; commit
expect_has "over the limit fails" "$(MQ_POLICY="$POL" run)" "FAIL store/es/full.txt:1 store-parity: listing: 15 characters, over the 10 limit"
expect_has "an unconfigured store-parity warns, not fails" "$(run --checks store-parity)" "WARN -:0 store-parity: enabled but preflight.parity_groups is empty"

echo "migration-ledger"
cat >"$POL" <<'Y'
preflight:
  checks: [migration-ledger]
  migrations:
    - dir: db
      pattern: "*.sql"
      numbering: sequential
Y
repo; put db/1.sql x; put db/2.sql x; commit; branch
put db/4.sql x; commit
expect_has "a gap is not the next free number" "$(MQ_POLICY="$POL" run)" "FAIL db/4.sql:1 migration-ledger: number 4 is not the next free one on main: expected 3"
git rm -q db/4.sql; put db/3.sql x; commit
expect "the next free number passes" "$(MQ_POLICY="$POL" rc)" "0"
git checkout -q main; put db/3.sql other; commit "base took 3"; git checkout -q pr
expect_has "a number the base's tip took after the fork collides" "$(MQ_POLICY="$POL" run)" "FAIL db/3.sql:1 migration-ledger: number 3 is already taken on main by db/3.sql"
repo; put db/9.sql x; commit; branch; put db/10.sql x; put db/11.sql x; commit
expect "numbers sort as numbers (10 after 9), and two new ones run on" "$(MQ_POLICY="$POL" rc)" "0"
sed -i.bak 's/sequential/increasing/' "$POL"
repo; put db/20260101.sql x; commit; branch; put db/20251231.sql x; commit
expect_has "increasing: a timestamp older than the newest fails" "$(MQ_POLICY="$POL" run)" "number 20251231 does not sort after main's newest (20260101)"

echo "test-names"
repo; branch
put m/src/commonTest/kotlin/ATest.kt $'class ATest {\n  @Test fun `adds one, then two`() {}\n  @Test fun adds_one_then_two() {}\n}\n'
put m/src/jvmTest/kotlin/BTest.kt $'class BTest {\n  @Test fun `jvm takes commas, fine`() {}\n}\n'
commit
out="$(run --checks test-names)"
expect_has "a comma in a commonTest backticked name fails" "$out" "FAIL m/src/commonTest/kotlin/ATest.kt:2 test-names: backticked name contains ','"
expect_lacks "a jvm-only test is not judged" "$out" "BTest"
repo; branch; put m/src/commonTest/kotlin/C.kt $'@Test fun `adds one then two`() {}\n'; commit
expect "a backticked name without punctuation passes" "$(rc --checks test-names)" "0"

echo "docs-drift"
repo; put src/a.kt $'fun oldHelper() = 1\nfun keptHelper() = 2\n'; put docs/guide.md $'Call `oldHelper()` first.\nThen `keptHelper`.\n'; commit; branch
put src/a.kt $'fun newHelper() = 1\nfun keptHelper() = 2\n'; commit
out="$(run --checks docs-drift)"
expect_has "a doc naming an identifier the diff removed warns, at its line" "$out" "WARN docs/guide.md:1 docs-drift: mentions \`oldHelper\`"
expect_lacks "an identifier still in the code is not flagged" "$out" "keptHelper"
expect "docs-drift only warns" "$(rc --checks docs-drift)" "0"
put src/b.kt $'fun oldHelper() = 3\n'; commit
expect_lacks "an identifier that only moved is not flagged" "$(run --checks docs-drift)" "oldHelper"

echo "pr-text-drift"
repo; branch; put src/real.sh $'echo\n'; commit "touch src/real.sh"
BODY="$(mktemp)"; TMPS+=("$BODY"); printf 'Changes `real.sh` and scripts/ghost.sh.\n' >"$BODY"
out="$(run --checks pr-text-drift --body "$BODY")"
expect_has "the PR text naming a file the diff does not touch warns" "$out" "WARN -:0 pr-text-drift: the PR text names scripts/ghost.sh"
expect_lacks "a file it does touch is fine, by its base name too" "$out" "names real.sh"
expect_lacks "and the commit message is read as well" "$out" "names src/real.sh"
printf 'Changes real.sh.\n' >"$BODY"
expect_has "a body naming only touched files passes" "$(PRBODY_FILE="$BODY" run --checks pr-text-drift)" "PASS -:0 pr-text-drift: ok"

echo "policy and custom checks"
repo; mkdir -p .merge-queue
put .merge-queue/config.yml $'preflight:\n  checks:\n    - name: test-names\n    - name: lint\n      cmd: \'grep -L ok "$@"\'\n      paths: ["*.txt"]\n'
commit; branch; put a.txt "bad"; commit
out="$(run)"
expect_has "with no MQ_POLICY the Policy is read from HEAD's tree" "$out" "PASS -:0 test-names: ok"
expect_lacks "and only its checks run" "$out" "shell-tooling"
expect_has "a custom check that fails is a FAIL naming its command" "$out" "FAIL a.txt:0 lint: \`grep -L ok \"\$@\"\` exited"
put a.txt "ok"; commit
expect_has "a custom check that exits 0 passes" "$(run)" "PASS -:0 lint: ok"
git checkout -q --detach main
expect_has "a custom check is skipped when the commit under review is not checked out" "$("$PRE" main pr 2>&1)" "WARN -:0 lint: skipped: pr is not checked out here"
git checkout -q pr
expect_has "an unknown check name fails" "$(run --checks nosuch)" "FAIL -:0 nosuch: unknown check"
repo; branch; put x.sh $'#!/bin/bash\ngit ls-files\n'; commit
out="$(run)"
expect_has "no Policy runs the defaults" "$out" "shell-tooling"
expect_has "including key-parity" "$out" "key-parity"
expect_lacks "but not the ones that need configuration" "$out" "migration-ledger"
put .merge-queue/config.yml $'preflight:\n  checks: {bad: 1}\n'; commit
expect_has "a Policy outside the YAML subset fails loudly" "$(run)" "FAIL .merge-queue/config.yml:0 policy:"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
