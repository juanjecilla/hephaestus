#!/bin/bash
# usage: unanswered.sh PR — how many of CodeRabbit's root inline comments on PR have no reply from
# anyone else. Prints the count and exits 0; exits 1, printing nothing, when the count is unknown.
# CodeRabbit is the exact login coderabbitai[bot], never any login that merely contains it.
# Env: REPO (owner/name, else the cwd's).
#
# A `@coderabbitai resolve` approves every open finding, so a caller resolves only on a 0 from
# here. A failed or partial fetch is an error, never 0: piped straight into `jq -s`, a failed
# `gh api` hands jq empty input, which counts as 0, and the pipeline's status is jq's.
pr=$1
R="${REPO:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}" || exit 1
[ -n "$R" ] || exit 1
raw="$(gh api "repos/$R/pulls/$pr/comments" --paginate --jq '.[]')" || exit 1
n="$(jq -s '
  ([.[]|select(.in_reply_to_id!=null and .user.login!="coderabbitai[bot]")|.in_reply_to_id]) as $answered
  | [.[]|select(.in_reply_to_id==null and .user.login=="coderabbitai[bot]")|select(.id as $i|$answered|index($i)|not)]|length' <<<"$raw")" || exit 1
[[ $n =~ ^[0-9]+$ ]] || exit 1
echo "$n"
