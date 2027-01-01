#!/bin/bash
# usage: rounds.sh PR — print `rounds=N majors=M unanswered=U` for CodeRabbit's reviews of PR.
#   rounds     CodeRabbit reviews that left at least one inline finding (each one is a round the PR was sent back;
#              the review state is no guide: CodeRabbit posts many of them as COMMENTED while the decision stays CHANGES_REQUESTED)
#   majors     root inline comments of the LATEST CodeRabbit review marked Major or Critical
#   unanswered root inline comments of CodeRabbit with no reply from anyone else
# Exits 1, printing nothing, when a count is unknown: a failed read is never 0 (at the round cap a 0 resolves and merges).
# CodeRabbit is the exact login coderabbitai[bot], never any login that merely contains it.
# Env: REPO (owner/name, else the cwd's).
pr=$1
R="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}" || exit 1
[ -n "$R" ] || exit 1
BOT='coderabbitai[bot]'
# Every page, then one jq over all of them: unpaginated, GitHub answers the oldest 30 items only.
reviews="$(gh api "repos/$R/pulls/$pr/reviews" --paginate --jq '.[]')" || exit 1
latest="$(jq -rs --arg bot "$BOT" '[.[]|select(.user.login == $bot)]|sort_by(.submitted_at)|last|.id // empty' <<<"$reviews")" || exit 1
comments="$(gh api "repos/$R/pulls/$pr/comments" --paginate --jq '.[]')" || exit 1
out="$(jq -s -r --arg bot "$BOT" --arg latest "${latest:-0}" '
  . as $all
  | [ $all[] | select(.user.login == $bot and .in_reply_to_id == null) ] as $roots
  | ($roots | map(.pull_request_review_id) | unique | length) as $rounds
  | ($roots | map(select(((.pull_request_review_id // 0)|tostring) == $latest and (.body|test("(Major|Critical)\\*\\* ·")))) | length) as $maj
  | ($roots | map(.id as $i | select(([$all[]|select(.in_reply_to_id == $i and .user.login != $bot)]|length) == 0)) | length) as $un
  | "rounds=\($rounds) majors=\($maj) unanswered=\($un)"' <<<"$comments")" || exit 1
[[ $out =~ ^rounds=[0-9]+\ majors=[0-9]+\ unanswered=[0-9]+$ ]] || exit 1
echo "$out"
