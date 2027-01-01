#!/bin/bash
# usage: fullreview.sh PR SINCE_ISO — wait for CodeRabbit's review after SINCE, then merge on approval.
# Env: POLL (seconds between polls, 60), REVIEW_WAIT (polls before giving up on a review, 60),
#      RESOLVE_WAIT (seconds after `@coderabbitai resolve`, 120),
#      CHECKS_TIMEOUT and EXTRA_CHECKS (see checks.sh), MERGE_FLAGS (--squash),
#      RATE_RETRY_MAX (longest stated rate-limit wait to sit out and ask again, 900),
#      RATE_MARGIN (seconds added to that wait, 60), STAMP (nextpr.sh's request record),
#      MAX_ROUNDS (CHANGES_REQUESTED reviews before the final round, 10), FINAL_RESOLVE (set by nextpr.sh).
#      REPO (owner/name, else the cwd's): every gh call names it, so the caller's directory and
#      GH_REPO never pick the repository.
pr=$1; since=$2
POLL="${POLL:-60}"
D="$(cd "$(dirname "$0")" && pwd)"
R="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
[ -n "$R" ] || { echo "STOP $pr: GitHub unreachable (could not read the repo's name; nothing is lost)"; exit 1; }

# wait_required_checks: the required checks plus EXTRA_CHECKS; a failed read is never green.
# Without it nothing may merge.
# shellcheck source=/dev/null  # checks.sh is linted on its own; its path is only known at run time
. "$D/checks.sh" 2>/dev/null || { echo "STOP $pr: checks.sh missing in $D"; exit 1; }

# Seconds CodeRabbit's newest rate-limit reply says to wait ("available in 1 minute and 5 seconds"), or empty.
stated_wait() {
  gh pr view "$pr" --repo "$R" --json comments -q "[.comments[]|select(.author.login==\"coderabbitai\" and .createdAt>\"$since\" and (.body|test(\"Review limit reached|review limit is currently reached|rate limit\")))]|last|.body // empty" \
    | grep -oE 'available in [0-9a-z ,]+' | grep -oE '[0-9]+ (hour|minute|second)' \
    | awk '/hour/{t+=$1*3600} /minute/{t+=$1*60} /second/{t+=$1} END{if (NR) print t}'
}

# A resolve approves every open finding, answered or not (queue.sh has the same guard). An
# unknown count (the comments request failed) is no 0: stop rather than resolve.
resolve_answered() {
  local unanswered
  unanswered=$(REPO="$R" "$D/unanswered.sh" "$pr") \
    || { echo "STOP $pr: could not count unanswered review comments"; exit 1; }
  [ "$unanswered" != 0 ] && { echo "STOP $pr: review state=CHANGES_REQUESTED inline=$unanswered unanswered"; exit 1; }
  gh pr comment "$pr" --repo "$R" --body "@coderabbitai resolve" >/dev/null; sleep "${RESOLVE_WAIT:-120}"
}

# A `gh` call that fails (the network dropped, the Mac slept) prints nothing, and nothing reads as "no
# review yet" or, for the rate-limit count, as "not 0": one PR was reported rate limited and another "no review"
# on a dead network. A failed read is not a poll: ask again, and give up only after NET_FAIL_MAX of them.
fails=0; polls=0
net_blip() {
  fails=$((fails + 1))
  if [ "$fails" -ge "${NET_FAIL_MAX:-30}" ]; then
    echo "STOP $pr: GitHub unreachable ($fails failed reads; the review request may already be posted, nothing is lost)"; exit 1
  fi
}
st=""; retried=""
# Final round (rounds.sh >= MAX_ROUNDS, every finding answered, none Major): no new review is spent. Resolve
# CodeRabbit's threads, read the decision and go on to the checks and the merge.
if [ -n "${FINAL_RESOLVE:-}" ]; then
  resolve_answered
  st=$(gh pr view "$pr" --repo "$R" --json reviewDecision -q .reviewDecision); polls="${REVIEW_WAIT:-60}"
fi
while [ "$polls" -lt "${REVIEW_WAIT:-60}" ]; do
  sleep "$POLL"
  st=$(gh pr view "$pr" --repo "$R" --json reviews -q "[.reviews[]|select(.author.login==\"coderabbitai\" and .submittedAt>\"$since\")|.state]|last // empty") || { net_blip; continue; }
  polls=$((polls + 1))
  [ -n "$st" ] && break
  rl=$(gh pr view "$pr" --repo "$R" --json comments -q "[.comments[]|select(.author.login==\"coderabbitai\" and .createdAt>\"$since\" and (.body|test(\"Review limit reached|review limit is currently reached|rate limit\")))]|length") || { net_blip; continue; }
  if [ "$rl" != "0" ]; then
    # The limit reply can land seconds after an approval of the head: that approval stands.
    # shellcheck disable=SC2016 # $h is jq's, not the shell's
    head_ok=$(gh pr view "$pr" --repo "$R" --json headRefOid,reviews -q '.headRefOid as $h|[.reviews[]|select(.author.login=="coderabbitai")]|last|(.state=="APPROVED" and .commit.oid==$h)') || { net_blip; continue; }
    [ "$head_ok" = "true" ] && { st=APPROVED; break; }
    # A short stated wait is the window's edge: CodeRabbit counts the hour from its own reply, a minute
    # or so after the request (one was refused with 37 seconds to go). Sit it out and ask once more.
    wait_s="$(stated_wait)"
    if [ -z "$retried" ] && [ -n "$wait_s" ] && [ "$wait_s" -le "${RATE_RETRY_MAX:-900}" ]; then
      retried=1; sleep $((wait_s + ${RATE_MARGIN:-60}))
      since=$(date -u -d '-1 min' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)
      gh pr comment "$pr" --repo "$R" --body "@coderabbitai full review" >/dev/null && { [ -n "${STAMP:-}" ] && date +%s >"$STAMP"; }
      continue
    fi
    echo "STOP $pr: rate limited (full review)"; exit 1
  fi
  # "Full review finished" with nothing new posts no review: fall back to the standing decision.
  fin=$(gh pr view "$pr" --repo "$R" --json comments -q "[.comments[]|select(.author.login==\"coderabbitai\" and .createdAt>\"$since\" and (.body|test(\"Full review finished\")))]|length") || { net_blip; continue; }
  if [ "$fin" != "0" ]; then
    st=$(gh pr view "$pr" --repo "$R" --json reviewDecision -q .reviewDecision) || { st=""; net_blip; continue; }
    [ "$st" = "APPROVED" ] && break
    resolve_answered
    st=$(gh pr view "$pr" --repo "$R" --json reviewDecision -q .reviewDecision); break
  fi
done
[ -z "$st" ] && { echo "STOP $pr: no full review in ${REVIEW_WAIT:-60} polls"; exit 1; }
echo "review $pr: $st"
# Anything short of an approval needs a fix; waiting longer would only wait for a newer review.
if [ "$st" != "APPROVED" ] && [ "$(gh pr view "$pr" --repo "$R" --json reviewDecision -q .reviewDecision)" != "APPROVED" ]; then
  # CodeRabbit posts a COMMENTED review and the APPROVED one seconds later (seen 3 times on one backlog,
  # each a false stop). Give the decision a moment to settle before calling it a stop.
  sleep "${SETTLE_WAIT:-30}"
  if [ "$(gh pr view "$pr" --repo "$R" --json reviewDecision -q .reviewDecision)" != "APPROVED" ]; then
    rinfo="$(REPO="$R" "$D/rounds.sh" "$pr" 2>/dev/null)"; rn=$(sed -n 's/.*rounds=\([0-9]*\).*/\1/p' <<<"$rinfo"); mj=$(sed -n 's/.*majors=\([0-9]*\).*/\1/p' <<<"$rinfo")
    if [ -n "$rn" ] && [ "$rn" -ge "${MAX_ROUNDS:-10}" ]; then
      if [ "${mj:-0}" -eq 0 ]; then
        echo "STOP $pr: review state=$st round=$rn/${MAX_ROUNDS:-10} FINAL majors=0: file one issue per finding, reply to each with its number, restart; the queue resolves and merges with no further review"
      else
        echo "STOP $pr: review state=$st round=$rn/${MAX_ROUNDS:-10} FINAL majors=$mj: fix ONLY the Major/Critical findings; file one issue per Minor/nit, reply to each; restart (rounds go on until a review has no Major)"
      fi
      exit 1
    fi
    echo "STOP $pr: review state=$st round=${rn:-?}/${MAX_ROUNDS:-10}"; exit 1
  fi
  st=APPROVED
fi
wait_required_checks "$pr" "$R" sleep "$POLL" || exit 1
# The approval can be an early one: replies that resolve CodeRabbit's threads earn an empty APPROVED,
# and the full review lands minutes later (approved 14:08, CHANGES_REQUESTED 14:19, merge refused
# by branch protection). Read the decision again after the CI wait, right before merging.
decision="$(gh pr view "$pr" --repo "$R" --json reviewDecision -q .reviewDecision)"
if [ "$decision" != "APPROVED" ]; then echo "STOP $pr: review state=$decision (a later review replaced the approval)"; exit 1; fi
# shellcheck disable=SC2086
gh pr merge "$pr" --repo "$R" ${MERGE_FLAGS:---squash} >/dev/null || {
  [ "$(gh pr view "$pr" --repo "$R" --json mergeable -q .mergeable 2>/dev/null)" = CONFLICTING ] \
    && echo "STOP $pr: merge conflict with base (approved; merge the base in, push, restart from it)" \
    || echo "STOP $pr: merge refused"
  exit 1
}
echo "merged $pr"
