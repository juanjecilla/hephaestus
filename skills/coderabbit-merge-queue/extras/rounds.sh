#!/bin/bash
# usage: rounds.sh PR — print `rounds=N majors=M unanswered=U` for CodeRabbit's reviews of PR.
#   rounds     CodeRabbit reviews that left at least one inline finding (each one is a round the PR was sent back;
#              the review state is no guide: CodeRabbit posts many of them as COMMENTED while the decision stays CHANGES_REQUESTED)
#   majors     root inline comments of the LATEST CodeRabbit review marked Major or Critical
#   unanswered root inline comments of CodeRabbit with no reply from anyone else
# Env: REPO (owner/name, else the cwd's).
pr=$1
R="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
BOT='coderabbit'
latest=$(gh api "repos/$R/pulls/$pr/reviews" --paginate --jq "[.[]|select(.user.login|test(\"$BOT\"))]|last|.id // empty" | tail -1)
gh api "repos/$R/pulls/$pr/comments" --paginate --jq '.[]' | jq -s -r --arg bot "$BOT" --arg latest "${latest:-0}" '
  . as $all
  | [ $all[] | select((.user.login|test($bot)) and .in_reply_to_id == null) ] as $roots
  | ($roots | map(.pull_request_review_id) | unique | length) as $rounds
  | ($roots | map(select(((.pull_request_review_id // 0)|tostring) == $latest and (.body|test("(Major|Critical)\\*\\* ·")))) | length) as $maj
  | ($roots | map(.id as $i | select(([$all[]|select(.in_reply_to_id == $i and (.user.login|test($bot)|not))]|length) == 0)) | length) as $un
  | "rounds=\($rounds) majors=\($maj) unanswered=\($un)"'
