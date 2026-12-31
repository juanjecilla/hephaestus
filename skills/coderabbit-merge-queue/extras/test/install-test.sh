#!/bin/bash
# shellcheck disable=SC2016
# Tests for bin/mq-install, in temporary destinations (never the real ~/.claude). Run by queue-test.sh; alone too:
#   extras/test/install-test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; X="$(dirname "$HERE")"; SKILL="$(dirname "$X")"
INSTALL="$SKILL/bin/mq-install"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "  ok   $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL $1"; }
expect()     { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_has() { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: '$3' not in: $2"; fi; }
TMPS=()
trap 'rm -rf "${TMPS[@]}"' EXIT
newdirs() { D="$(mktemp -d)"; TMPS+=("$D"); DEST="$D/skills"; AG="$D/agents"; }
SIX="coderabbit-merge-queue merge-queue-run merge-queue-fix merge-queue-preflight merge-queue-bots coderabbit-pre-review"

echo "mq-install: the dry run is the default"
newdirs
out="$("$INSTALL" --dest "$DEST" --agents "$AG" 2>&1)"; rc=$?
expect "a dry run exits 0" "$rc" 0
expect_has "it says it is a dry run" "$out" "dry run"
expect "and creates nothing" "$([ -e "$DEST" ] || [ -e "$AG" ] && echo yes || echo no)" "no"

echo "mq-install: --apply links every skill and the fixer agents"
out="$("$INSTALL" --apply --dest "$DEST" --agents "$AG" 2>&1)"; rc=$?
expect "an apply exits 0" "$rc" 0
for s in $SIX; do
  expect "$s is a symlink into this checkout" "$(readlink "$DEST/$s" | grep -c "/skills/$s\$")" 1
done
expect "the fixer agents are linked into the agents folder" "$(find "$AG" -name '*.md' -exec basename {} \; | sort | tr '\n' ' ')" "merge-queue-fixer-opus.md merge-queue-fixer.md "
expect "the linked router is the one with bin/mq-install" "$([ -x "$DEST/coderabbit-merge-queue/bin/mq-install" ] && echo yes)" "yes"

echo "mq-install: a second apply changes nothing"
out="$("$INSTALL" --apply --dest "$DEST" --agents "$AG" 2>&1)"
expect_has "the installed ones say so" "$out" "already installed: coderabbit-merge-queue"

echo "mq-install: an existing entry is never overwritten without --force"
newdirs; mkdir -p "$DEST/merge-queue-run"; echo mine >"$DEST/merge-queue-run/keep.txt"
out="$("$INSTALL" --apply --dest "$DEST" --agents "$AG" 2>&1)"
expect_has "the existing folder is reported" "$out" "exists, left alone: $DEST/merge-queue-run"
expect "and its file is still there" "$(cat "$DEST/merge-queue-run/keep.txt")" "mine"
expect "and it is still a folder, not a link" "$([ -L "$DEST/merge-queue-run" ] && echo link || echo dir)" "dir"

echo "mq-install: --force moves it aside first"
out="$("$INSTALL" --apply --force --dest "$DEST" --agents "$AG" 2>&1)"
expect "the old folder is kept under a backup" "$(find "$DEST/.mq-backup-"*/merge-queue-run/keep.txt 2>/dev/null | wc -l | tr -d ' ')" 1
expect "and the skill is linked now" "$([ -L "$DEST/merge-queue-run" ] && echo link)" "link"

echo "mq-install: --copy copies instead of linking"
newdirs
"$INSTALL" --apply --copy --dest "$DEST" --agents "$AG" >/dev/null 2>&1; rc=$?
expect "a copy install exits 0" "$rc" 0
expect "the copied router is a real folder with bin/mq" "$([ -d "$DEST/coderabbit-merge-queue" ] && [ ! -L "$DEST/coderabbit-merge-queue" ] && [ -x "$DEST/coderabbit-merge-queue/bin/mq" ] && echo yes)" "yes"

echo "mq-install: a missing source is refused"
TMPCOPY="$(mktemp -d)"; TMPS+=("$TMPCOPY")
mkdir -p "$TMPCOPY/skills/coderabbit-merge-queue/bin"; cp "$INSTALL" "$TMPCOPY/skills/coderabbit-merge-queue/bin/"
out="$("$TMPCOPY/skills/coderabbit-merge-queue/bin/mq-install" --apply --dest "$TMPCOPY/d" --agents "$TMPCOPY/a" 2>&1)"; rc=$?
expect "a checkout with a skill missing exits 1" "$rc" 1
expect_has "and names the missing source" "$out" "missing source"
expect "and installs nothing" "$([ -e "$TMPCOPY/d" ] && echo yes || echo no)" "no"

echo "mq-install: bad usage"
"$INSTALL" --nope >/dev/null 2>&1; expect "an unknown flag exits 2" "$?" 2

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
