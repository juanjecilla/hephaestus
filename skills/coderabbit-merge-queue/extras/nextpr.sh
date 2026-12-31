#!/bin/bash
# usage: nextpr.sh PR [WINDOW] — wait out the review window, ask for a full review, merge only on APPROVED.
# Env: REPO (owner/name, else the cwd's), STAMP (file holding when this queue last asked for a review),
#      MARGIN (seconds added to the window, 180: CodeRabbit starts its hour at its own reply, not at ours),
#      MERGEABLE_POLL (seconds between asks while GitHub reports mergeable UNKNOWN, 10),
#      MAX_ROUNDS (CHANGES_REQUESTED reviews a PR may take before its findings become issues, 10),
#      FIX_ALL_THROUGH (rounds that fix every valid finding, 5; past it a round with no Major becomes issues),
#      MQ_PREFLIGHT (1 runs bin/preflight before the review is requested; a FAIL stops with no review spent; default 0).
#
# The window runs from the last review request, not from the last merge. Sleeping a full WINDOW after
# each merge put the previous PR's CI wait on top of the window: one PR merged at 06:14, another was asked
# at 07:14, approved at 07:23 and then waited 35 more minutes for the CI its update-branch started.
pr=$1; window=${2:-3600}; D="$(cd "$(dirname "$0")" && pwd)"
R="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
STAMP="${STAMP:-${MERGE_QUEUE_HOME:-$HOME/.cache/merge-queue-run}/.last-request-${R//\//_}}"
# The PR is still a draft here, so this push spends no review, and its CI runs during the wait.
gh pr update-branch "$pr" --repo "$R" >/dev/null 2>&1
last=$(cat "$STAMP" 2>/dev/null || true)
margin=${MARGIN:-180}; [ "$window" -eq 0 ] && margin=0
if [[ "$last" =~ ^[0-9]+$ ]]; then wait=$((last + window + margin - $(date +%s))); else wait=$((window + margin)); fi
[ "$wait" -gt $((window + margin)) ] && wait=$((window + margin))
[ "$wait" -gt 0 ] && sleep "$wait"
# A required check that already failed fails the merge whatever the review says: stop before the
# review is spent. One PR went red at 08:29 and was reviewed three more times before anything noticed.
if gh pr checks "$pr" --repo "$R" --required --json bucket -q '.[].bucket' 2>/dev/null | grep -qE 'fail|cancel'; then
  echo "STOP $pr: CI failing before review (no review spent)"; exit 1
fi
# Again, in case the base moved during the wait (still a draft, still free).
gh pr update-branch "$pr" --repo "$R" >/dev/null 2>&1
# A conflict makes update-branch fail quietly and the merge refuse after the approval: stop first.
# Two PRs each spent a review and were then refused, because the PR merged ahead of them
# touched the same lines. GitHub answers UNKNOWN while it recomputes after a push; ask again.
for _ in 1 2 3 4 5 6; do
  m=$(gh pr view "$pr" --repo "$R" --json mergeable -q .mergeable 2>/dev/null)
  [ "$m" = UNKNOWN ] || break; sleep "${MERGEABLE_POLL:-10}"
done
if [ "$m" = CONFLICTING ]; then echo "STOP $pr: merge conflict with base (no review spent)"; exit 1; fi
# Round cap (MAX_ROUNDS, default 10): from the cap on, only Major/Critical findings are fixed; Minor findings
# and nits become issues. Rounds go on while the latest review has a Major. Unanswered findings stop the queue
# (no review spent); a latest review with a Major and all answered gets another review (falls through); a latest
# review with none, all answered, is resolved and merged with no further review.
rinfo="$("$D/rounds.sh" "$pr" 2>/dev/null)"
rn=$(sed -n 's/.*rounds=\([0-9]*\).*/\1/p' <<<"$rinfo"); mj=$(sed -n 's/.*majors=\([0-9]*\).*/\1/p' <<<"$rinfo"); un=$(sed -n 's/.*unanswered=\([0-9]*\).*/\1/p' <<<"$rinfo")
[ -n "${FINAL_ISSUES_ONLY:-}" ] && mj=0   # owner ruling: past the cap every finding becomes an issue, no more fixing
# Past FIX_ALL_THROUGH (default 5), below the cap, a latest review with no Major is handled the same way: its
# findings became issues, so it is resolved and merged with no further review.
if [ -n "$rn" ] && { [ "$rn" -ge "${MAX_ROUNDS:-10}" ] || { [ "$rn" -gt "${FIX_ALL_THROUGH:-5}" ] && [ "${mj:-0}" -eq 0 ]; }; }; then
  if [ "${un:-0}" -gt 0 ]; then
    if [ "$rn" -ge "${MAX_ROUNDS:-10}" ]; then
      echo "STOP $pr: round cap ${MAX_ROUNDS:-10} reached, $un findings unanswered: fix the Major ones, file an issue per Minor/nit, reply to each (no review spent)"
    else
      echo "STOP $pr: round $rn past ${FIX_ALL_THROUGH:-5} with no Major, $un findings unanswered: file an issue per finding, reply to each (no review spent)"
    fi
    exit 1
  fi
  if [ "${mj:-0}" -eq 0 ]; then
    gh pr ready "$pr" --repo "$R" >/dev/null 2>&1 || { echo "STOP $pr: could not mark it ready (GitHub unreachable? no review spent)"; exit 1; }
    since=$(date -u -d '-1 min' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)
    FINAL_RESOLVE=1 STAMP="$STAMP" exec "$D/fullreview.sh" "$pr" "$since"
  fi
fi
# Preflight (MQ_PREFLIGHT=1, default off): the deterministic gate, while the PR is still a draft and nothing is
# spent. Every line goes to the log; the first FAIL is the stop reason. PREFLIGHT overrides the path (a hand-run
# copy of extras/ has no bin/). PREFLIGHT_GIT_DIR, MQ_POLICY and PREREVIEW pass through to it.
if [ "${MQ_PREFLIGHT:-0}" = 1 ]; then
  pf="${PREFLIGHT:-$D/../bin/preflight}"
  [ -x "$pf" ] || { echo "STOP $pr: preflight missing at $pf (no review spent)"; exit 1; }
  pout="$(REPO="$R" "$pf" "$pr" 2>&1)"; prc=$?
  while IFS= read -r line; do echo "preflight $line"; done <<<"$pout"
  if [ "$prc" -ne 0 ]; then
    first="$(grep -m1 '^FAIL ' <<<"$pout" | sed 's/^FAIL //')"
    echo "STOP $pr: preflight failed: ${first:-exit $prc} (no review spent)"; exit 1
  fi
fi
# A refused call is a dropped network, not an answer: stop here, before anything is asked or recorded.
gh pr ready "$pr" --repo "$R" >/dev/null 2>&1 \
  || { echo "STOP $pr: could not mark it ready (GitHub unreachable? no review spent)"; exit 1; }
since=$(date -u -d '-1 min' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)
gh pr comment "$pr" --repo "$R" --body "@coderabbitai full review" >/dev/null \
  || { echo "STOP $pr: could not ask for the review (GitHub unreachable? nothing spent, no request recorded)"; exit 1; }
date +%s >"$STAMP"
STAMP="$STAMP" "$D/fullreview.sh" "$pr" "$since"
