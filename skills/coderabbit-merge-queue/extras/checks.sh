#!/bin/bash
# The CI wait shared by fullreview.sh and ../queue.sh, which source this file.
#   wait_required_checks PR REPO PAUSE...   PAUSE is the command run between polls
# Returns 0 only when every required check, and every extra check that applies, is green.
# Otherwise it prints one STOP line and returns 1.
# Env: EXTRA_CHECKS   check names to wait for although no ruleset requires them, separated by `|`
#                     (default: default_extra_checks below; empty switches them off)
#      CHECKS_TIMEOUT seconds to wait (default 5400; 10800 while an extra check applies)
#      NET_FAIL_MAX   failed reads in a row before giving up (30)

# The per-repo list lives here, not in a config file or a start line: every run copies `extras/*.sh`,
# so a new run cannot lose it.
default_extra_checks() {
  case "$1" in
    # Example: a repo whose `ios` job runs on ready PRs only and reports as `iOS gate`, which no ruleset requires.
    owner/app) echo "iOS gate" ;;
  esac
}

# Reads workflow YAML on stdin; succeeds when a job reports under exactly the name $1. The name may be a
# literal inside an expression (`${{ draft && 'iOS gate (draft, not run)' || 'iOS gate' }}`). Comments and
# step names do not count. A reusable workflow's `caller / job` names are not resolved.
job_defined() {
  CHECK_NAME="$1" awk '
    function finish() { if (job == want && !named) found = 1 }
    BEGIN { want = ENVIRON["CHECK_NAME"]; sq = sprintf("%c", 39) }
    { sub(/\r$/, "") }
    /^[ \t]*(#|$)/ { next }
    { match($0, /^ */); ind = RLENGTH }
    ind == 0 { finish(); job = ""; injobs = /^jobs:/; jobind = 0; next }
    !injobs { next }
    !jobind { jobind = ind }
    ind == jobind { finish(); job = $0; sub(/^ */, "", job); sub(/:.*/, "", job); named = 0; propind = 0; next }
    !propind { propind = ind }
    ind == propind && /^ *name:/ {
      named = 1; v = $0; sub(/^ *name:[ \t]*/, "", v)
      if (index(v, sq want sq) || index(v, "\"" want "\"")) found = 1
      sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
      if (v == want) found = 1
    }
    END { finish(); exit !found }'
}

# Every workflow file on the PR's base branch, as text. No output: the branch has none. Fails when GitHub does.
base_workflows() { # pr repo
  local base
  base="$(gh pr view "$1" --repo "$2" --json baseRefName --jq .baseRefName 2>/dev/null)" && [ -n "$base" ] || return 1
  # shellcheck disable=SC2016 # GraphQL's variables, not the shell's
  gh api graphql -f query='query($o:String!,$n:String!,$e:String!){repository(owner:$o,name:$n){object(expression:$e){... on Tree{entries{name object{... on Blob{text}}}}}}}' \
    -f o="${2%%/*}" -f n="${2#*/}" -f e="$base:.github/workflows" \
    --jq '.data.repository.object.entries[]?|select(.name|test("[.]ya?ml$"))|.object.text // empty' 2>/dev/null
}

# Only the checks the base branch *requires*, plus the extra ones: an optional check can sit "queued"
# forever (GitHub's own `.github/dependabot.yml` check did, for 39 hours on one PR), and an unbounded
# `gh pr checks --watch` on every check stalled the whole queue behind it.
wait_required_checks() {
  local pr="$1" repo="$2"; shift 2
  local start=$SECONDS fails=0 known="" extras="" names name yaml out rc read_ok waiting state limit
  names="${EXTRA_CHECKS-$(default_extra_checks "$repo")}"
  [ -n "$names" ] || known=1
  while :; do
    read_ok=1; waiting=""

    out="$(gh pr checks "$pr" --repo "$repo" --required --json bucket --jq '.[].bucket' 2>&1)"; rc=$?
    if grep -qxE 'fail|cancel' <<<"$out"; then echo "STOP $pr: CI failing"; return 1; fi
    if grep -qx pending <<<"$out"; then waiting="required"
    # gh exits non-zero for "none" too. That is an answer; any other failure is not, and is never green.
    elif [ "$rc" -ne 0 ] && ! grep -qE 'no (required )?checks reported' <<<"$out"; then read_ok=""; fi

    # A check the base does not define yet would never appear, so ask once what it defines.
    if [ -z "$known" ]; then
      if yaml="$(base_workflows "$pr" "$repo")"; then
        known=1
        while IFS= read -r name; do
          [ -n "$name" ] && job_defined "$name" <<<"$yaml" && extras="$extras$name"$'\n'
        done <<<"$(tr '|' '\n' <<<"$names")"
      else read_ok=""; fi
    fi

    if [ -n "$extras" ]; then
      out="$(gh pr checks "$pr" --repo "$repo" --json name,bucket --jq '.[]|"\(.bucket)\t\(.name)"' 2>&1)"; rc=$?
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        # Exact name: `iOS gate (draft, not run)` is another check.
        state="$(CHECK_NAME="$name" awk -F'\t' '$2 == ENVIRON["CHECK_NAME"] { print $1 }' <<<"$out")"
        if grep -qxE 'fail|cancel' <<<"$state"; then echo "STOP $pr: CI failing ($name)"; return 1; fi
        # Only a pass counts. Missing means its run has not got that far.
        if [ -z "$state" ] || grep -qvx pass <<<"$state"; then
          waiting="${waiting:+$waiting, }$name: $(tr '\n' ' ' <<<"${state:-missing}" | sed 's/ *$//')"
        fi
      done <<<"$extras"
      if [ "$rc" -ne 0 ] && ! grep -qE "^(pass|pending|skipping)"$'\t'"|no checks reported" <<<"$out"; then read_ok=""; fi
    fi

    if [ -n "$read_ok" ]; then
      fails=0
      [ -z "$waiting" ] && return 0
    else
      fails=$((fails + 1)); waiting="${waiting:+$waiting, }GitHub did not answer"
      if [ "$fails" -ge "${NET_FAIL_MAX:-30}" ]; then
        echo "STOP $pr: GitHub unreachable ($fails failed reads of the checks; nothing is lost)"; return 1
      fi
    fi
    # `ios` may run 75 minutes and has waited 75 more for a runner.
    if [ -n "$extras" ]; then limit="${CHECKS_TIMEOUT:-10800}"; else limit="${CHECKS_TIMEOUT:-5400}"; fi
    if [ $((SECONDS - start)) -ge "$limit" ]; then
      echo "STOP $pr: required checks still pending after ${limit}s ($waiting)"; return 1
    fi
    "$@"
  done
}
