#!/usr/bin/env bash
# Collect the facts for a release-train check from GitHub, read-only.
# Usage: collect.sh [N_RUNS]   (run inside the repo; needs gh, jq, git)
# Workflow file names are overridable for repos that name them differently:
#   TRAIN_WF PROMOTE_WF RC_WF RELEASE_WF RAMP_WF  (defaults: release-train.yml ...)
# A query that fails is printed as UNAVAILABLE with the first line of its stderr.
# It is never shown as an empty section: "no rows" and "could not look" differ.
set -uo pipefail
N="${1:-5}"
TRAIN_WF="${TRAIN_WF:-release-train.yml}"
PROMOTE_WF="${PROMOTE_WF:-release-promote.yml}"
RC_WF="${RC_WF:-release-rc.yml}"
RELEASE_WF="${RELEASE_WF:-release.yml}"
RAMP_WF="${RAMP_WF:-play-rollout-ramp.yml}"
# Runs fetched before any branch filter, so busy feature branches cannot push a release run out of the window.
FETCH=200
# CI runs read per branch, then filtered to the head commit: a cap on the branch's runs as a whole
# would let the head's own runs fall out of the window when it triggers several workflows.
CI_FETCH=200

ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT

# scrub: strip URL userinfo (user:token@) from any text this script prints. Origin URLs and git or
# gh error lines can carry a credential; the repository name is all the output needs from them.
scrub() { sed -E 's#(://)[^[:space:]/]*@#\1#g'; }

# The audited repository is origin, read once. Git and gh both use it: every gh call names it with
# --repo, so a fork checkout cannot mix its git refs with the runs, PRs and issues of another repo.
ORIGIN_URL=$(git config --get remote.origin.url 2>/dev/null)
REPO=""
if [[ "$ORIGIN_URL" =~ github\.com[:/]+([^/]+)/([^/]+)$ ]]; then
  REPO="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
fi
if [ -n "$REPO" ]; then
  echo "# repository: $REPO (origin)"
else
  echo "# repository: (UNAVAILABLE: origin is not a GitHub repository)"
fi

# gh against the audited repository; every call site below goes through this function
gh() {
  if [ -z "$REPO" ]; then
    echo "origin is not a GitHub repository" >&2
    return 1
  fi
  local verb="$1" noun="$2"
  shift 2
  command gh "$verb" "$noun" --repo "$REPO" "$@"
}

# unavailable LABEL: report a failed query with the first line of its stderr
unavailable() {
  local msg
  msg=$(head -n1 "$ERR" 2>/dev/null | scrub)
  echo "(UNAVAILABLE: $1${msg:+: $msg})"
}

# show LABEL CMD...: print CMD's stdout, or UNAVAILABLE when CMD fails
show() {
  local label="$1" out
  shift
  if out=$("$@" 2>"$ERR"); then
    [ -n "$out" ] && printf '%s\n' "$out"
  else
    unavailable "$label"
  fi
}

# Live release and hotfix heads, read once: "<sha> refs/heads/<branch>" per line.
if LIVE=$(git ls-remote --heads origin 'release/*' 'hotfix/*' 2>"$ERR"); then
  LIVE_OK=1
else
  LIVE_OK=0
  LIVE_ERR=$(head -n1 "$ERR" | scrub)
fi

runs() { # workflow, branch-filter (jq regex, optional)
  echo "## $1"
  local out
  if ! out=$(gh run list --workflow "$1" --limit "$FETCH" \
      --json databaseId,createdAt,event,headBranch,status,conclusion,displayTitle 2>"$ERR"); then
    if grep -qi 'could not find any workflows' "$ERR"; then
      echo "(workflow not found)"
    else
      unavailable "run query for $1"
    fi
    return
  fi
  # the branch filter runs first, and the N cap applies to its matches only
  printf '%s\n' "$out" | jq -r --arg re "${2:-.}" --argjson n "$N" \
    '[.[] | select(.headBranch|test($re))] | .[:$n][]
      | "\(.databaseId) \(.createdAt) \(.event) \(.headBranch) \(.status)/\(.conclusion) \(.displayTitle)"'
}

runs "$TRAIN_WF"
# RC runs also fire on ordinary feature branches that edit the workflow; only release/hotfix count
runs "$RC_WF" '^(release|hotfix)/'
runs "$PROMOTE_WF"
runs "$RELEASE_WF"
runs "$RAMP_WF"

echo "## release issues (state = in flight if open)"
show "release issue query" gh issue list --state all --search 'Release in:title' --limit 100 \
  --json number,title,state --jq '[.[]|select(.title|test("^Release [0-9]"))][:6][]|"#\(.number) \(.state) \(.title)"'

echo "## open release-blocker issues/PRs"
show "release-blocker issue query" gh issue list --label release-blocker --json number,title \
  --jq '.[]|"issue #\(.number) \(.title)"'
show "release-blocker PR query" gh pr list --label release-blocker --json number,title \
  --jq '.[]|"pr #\(.number) \(.title)"'

echo "## open PRs into release/* or hotfix/*"
if [ "$LIVE_OK" != 1 ]; then
  echo "(UNAVAILABLE: ls-remote of release/hotfix heads${LIVE_ERR:+: $LIVE_ERR})"
elif [ -z "$LIVE" ]; then
  echo "(no live release or hotfix branches)"
else
  # one query per live base: a single list capped at N would miss an older PR into a release branch
  while read -r _ ref; do
    b=${ref#refs/heads/}
    show "PRs into $b" gh pr list --base "$b" --state open --limit 1000 \
      --json number,title,baseRefName --jq '.[]|"#\(.number) \(.baseRefName) \(.title)"'
  done < <(printf '%s\n' "$LIVE")
fi

echo "## back-merge PRs"
show "back-merge PR query" gh pr list --state all --search 'back-merge in:title' --limit 3 \
  --json number,state,headRefName,mergedAt --jq '.[]|"#\(.number) \(.state) \(.headRefName) \(.mergedAt)"'

echo "## main commits not in develop (want 0)"
# The fetch writes both branches to the remote-tracking refs the count reads. A remote that tracks
# only develop would otherwise leave origin/main stale, and the count would print a false 0.
# The count runs only after a successful fetch, and never on a shallow clone: a shallow boundary
# makes commits look missing from develop when develop already has them.
if ! git fetch -q origin "+refs/heads/main:refs/remotes/origin/main" \
    "+refs/heads/develop:refs/remotes/origin/develop" 2>"$ERR"; then
  unavailable "fetch of main and develop, containment not checked"
elif [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
  echo "(UNAVAILABLE: shallow clone, containment not checked: the history is incomplete)"
elif ! count=$(git rev-list --count origin/develop..origin/main 2>"$ERR"); then
  unavailable "containment count (main/develop refs missing)"
else
  echo "$count"
fi

echo "## GitHub releases"
show "release list" gh release list --limit 5
echo
echo "## live release branches: head vs CI"
if [ "$LIVE_OK" != 1 ]; then
  echo "(UNAVAILABLE: ls-remote of release/hotfix heads${LIVE_ERR:+: $LIVE_ERR})"
elif [ -z "$LIVE" ]; then
  echo "(no live release or hotfix branches)"
else
  while read -r sha ref; do
    b=${ref#refs/heads/}
    echo "$b ${sha:0:8}"
    if ! out=$(gh run list --branch "$b" --limit "$CI_FETCH" \
        --json databaseId,headSha,status,conclusion,workflowName 2>"$ERR"); then
      echo "  $(unavailable "CI query for $b")"
    else
      # every run of the head commit, whatever the workflow and however many there are: no row cap
      mine=$(printf '%s' "$out" | jq -c --arg sha "$sha" '[.[] | select(.headSha == $sha)]')
      if [ "$(jq 'length' <<<"$mine")" = 0 ]; then
        echo "  no CI runs for commit ${sha:0:8} on this branch (investigate)"
      else
        jq -r '.[]|"  run@\(.headSha[0:8]) \(.workflowName) \(.status)/\(.conclusion // "-") (id \(.databaseId))"' <<<"$mine"
      fi
      # the branch's runs were read up to the limit: say so, rather than imply nothing older exists
      if [ "$(printf '%s' "$out" | jq 'length')" -ge "$CI_FETCH" ]; then
        echo "  (only the newest $CI_FETCH runs of this branch were read)"
      fi
    fi
  done < <(printf '%s\n' "$LIVE")
fi
