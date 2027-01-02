#!/usr/bin/env bash
# Collect the facts for a release-train check from GitHub, read-only on the remote (see Writes below).
# Usage: collect.sh [N_RUNS]   (run inside the repo; needs gh, jq, git)
# Workflow file names are overridable for repos that name them differently:
#   TRAIN_WF PROMOTE_WF RC_WF RELEASE_WF RAMP_WF  (defaults: release-train.yml ...)
#
# Invariants (every read below keeps all three; a new read must too):
#   1. A list read is either read to the end, or its output says INCOMPLETE. A deliberate
#      "newest K" view says so in its header.
#   2. A failed, truncated or unparseable read prints UNAVAILABLE (with the first line of its
#      stderr) or INCOMPLETE, never an empty or clean section: "no rows" and "could not look" differ.
#   3. Every ref and ref pattern is fully qualified (refs/heads/..., refs/remotes/...), so a local
#      branch named like a remote-tracking ref, or a branch that merely ends in release/..., never
#      stands in for the one meant.
# Writes: none on the remote. Locally the only refs written are the two tracking refs,
# refs/remotes/origin/main and refs/remotes/origin/develop (the fetch below). That fetch writes no tag
# refs and leaves FETCH_HEAD alone; the objects it downloads are the only other local write.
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
# Issue and PR lists are read up to this many results (GitHub search returns at most 1000).
LIST_FETCH=1000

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

# emit LABEL JSON LIMIT WANT SELECT FORMAT [RE]: print the rows of a JSON array read with --limit
# LIMIT. SELECT filters (jq, $re is RE), WANT caps the matches (0 = no cap) and FORMAT renders one.
# An answer that is not an array is UNAVAILABLE. A full window (LIMIT results) that yields fewer than
# WANT matches, or any full window when WANT is 0, says INCOMPLETE: older matches may exist.
emit() {
  local label="$1" json="$2" limit="$3" want="$4" sel="$5" fmt="$6" re="${7:-.}" n m rows
  if ! n=$(jq -e 'if type == "array" then length else error("the answer is not a JSON list") end' \
      <<<"$json" 2>"$ERR"); then
    unavailable "$label (unreadable answer)"
    return
  fi
  if ! m=$(jq --arg re "$re" "[.[] | select($sel)] | length" <<<"$json" 2>"$ERR") ||
     ! rows=$(jq -r --arg re "$re" --argjson w "$want" \
       "[.[] | select($sel)] | (if \$w > 0 then .[:\$w] else . end)[] | $fmt" <<<"$json" 2>"$ERR"); then
    unavailable "$label (unreadable answer)"
    return
  fi
  [ -n "$rows" ] && printf '%s\n' "$rows"
  if [ "$n" -ge "$limit" ] && { [ "$want" = 0 ] || [ "$m" -lt "$want" ]; }; then
    echo "(INCOMPLETE: $label read only the newest $limit results; older matches may exist)"
  fi
}

# list LABEL LIMIT WANT SELECT FORMAT -- GH-ARGS...: run gh GH-ARGS --limit LIMIT, then emit
list() {
  local label="$1" limit="$2" want="$3" sel="$4" fmt="$5" out
  shift 6
  if out=$(gh "$@" --limit "$limit" 2>"$ERR"); then
    emit "$label" "$out" "$limit" "$want" "$sel" "$fmt"
  else
    unavailable "$label"
  fi
}

# Live release and hotfix heads, read once: "<sha> refs/heads/<branch>" per line. The patterns are
# fully qualified: ls-remote matches a pattern against the tail of a ref, so 'release/*' alone would
# also list refs/heads/feat/release/x as a live release branch.
if LIVE=$(git ls-remote --heads origin 'refs/heads/release/*' 'refs/heads/hotfix/*' 2>"$ERR"); then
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
  # the branch filter runs first, and the N cap applies to its matches only ($re is jq's, not bash's)
  # shellcheck disable=SC2016
  emit "run query for $1" "$out" "$FETCH" "$N" '.headBranch | test($re)' \
    '"\(.databaseId) \(.createdAt) \(.event) \(.headBranch) \(.status)/\(.conclusion) \(.displayTitle)"' \
    "${2:-.}"
}

runs "$TRAIN_WF"
# RC runs also fire on ordinary feature branches that edit the workflow; only release/hotfix count
runs "$RC_WF" '^(release|hotfix)/'
runs "$PROMOTE_WF"
runs "$RELEASE_WF"
runs "$RAMP_WF"

echo "## release issues (state = in flight if open)"
# the title filter runs on everything read, and the cap of six applies to its matches only
list "release issue query" "$LIST_FETCH" 6 '.title | test("^Release [0-9]")' '"#\(.number) \(.state) \(.title)"' -- \
  issue list --state all --search 'Release in:title sort:created-desc' --json number,title,state

echo "## open release-blocker issues/PRs"
list "release-blocker issue query" "$LIST_FETCH" 0 true '"issue #\(.number) \(.title)"' -- \
  issue list --label release-blocker --json number,title
list "release-blocker PR query" "$LIST_FETCH" 0 true '"pr #\(.number) \(.title)"' -- \
  pr list --label release-blocker --json number,title

echo "## open PRs into release/* or hotfix/*"
if [ "$LIVE_OK" != 1 ]; then
  echo "(UNAVAILABLE: ls-remote of release/hotfix heads${LIVE_ERR:+: $LIVE_ERR})"
elif [ -z "$LIVE" ]; then
  echo "(no live release or hotfix branches)"
else
  # one query per live base: a single list capped at N would miss an older PR into a release branch
  while read -r _ ref; do
    b=${ref#refs/heads/}
    list "PRs into $b" "$LIST_FETCH" 0 true '"#\(.number) \(.baseRefName) \(.title)"' -- \
      pr list --base "$b" --state open --json number,title,baseRefName
  done < <(printf '%s\n' "$LIVE")
fi

echo "## back-merge PRs (newest 3)"
show "back-merge PR query" gh pr list --state all --search 'back-merge in:title sort:created-desc' --limit 3 \
  --json number,state,headRefName,mergedAt --jq '.[]|"#\(.number) \(.state) \(.headRefName) \(.mergedAt)"'

echo "## main commits not in develop (want 0)"
# The fetch writes both branches to the remote-tracking refs the count reads. A remote that tracks
# only develop would otherwise leave origin/main stale, and the count would print a false 0.
# The count runs only after a successful fetch, and never on a shallow clone: a shallow boundary
# makes commits look missing from develop when develop already has them.
# The fetch writes the two tracking refs and nothing else: --no-tags stops tag auto-follow (a tag the
# remote created since the last fetch would be imported), and --no-write-fetch-head leaves FETCH_HEAD,
# the target of a user's next `git merge FETCH_HEAD`, as it was. Git before 2.29 has no such flag, so
# there the fetch is not run at all: a fetch that would write FETCH_HEAD is not a read-only audit.
FETCH_HELP=$(git fetch -h 2>&1)
if [[ "$FETCH_HELP" != *write-fetch-head* ]]; then
  echo "(UNAVAILABLE: this git cannot fetch without writing FETCH_HEAD (needs 2.29), containment not checked)"
elif ! git fetch -q --no-tags --no-write-fetch-head origin "+refs/heads/main:refs/remotes/origin/main" \
    "+refs/heads/develop:refs/remotes/origin/develop" 2>"$ERR"; then
  unavailable "fetch of main and develop, containment not checked"
elif ! shallow=$(git rev-parse --is-shallow-repository 2>"$ERR") ||
     { [ "$shallow" != true ] && [ "$shallow" != false ]; }; then
  # a failed check is not "not shallow"
  unavailable "shallow-clone check, containment not checked"
elif [ "$shallow" = true ]; then
  echo "(UNAVAILABLE: shallow clone, containment not checked: the history is incomplete)"
elif ! count=$(git rev-list --count refs/remotes/origin/develop..refs/remotes/origin/main 2>"$ERR"); then
  unavailable "containment count (main/develop refs missing)"
else
  echo "$count"
fi

echo "## GitHub releases (newest 5)"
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
    elif ! total=$(jq -e 'if type == "array" then length else error("the answer is not a JSON list") end' \
        <<<"$out" 2>"$ERR") ||
        ! mine=$(jq -c --arg sha "$sha" '[.[] | select(.headSha == $sha)]' <<<"$out" 2>"$ERR"); then
      echo "  $(unavailable "CI query for $b (unreadable answer)")"
    else
      # every run of the head commit, whatever the workflow and however many there are: no row cap
      if [ "$(jq 'length' <<<"$mine")" = 0 ]; then
        echo "  no CI runs for commit ${sha:0:8} on this branch (investigate)"
      else
        jq -r '.[]|"  run@\(.headSha[0:8]) \(.workflowName) \(.status)/\(.conclusion // "-") (id \(.databaseId))"' <<<"$mine"
      fi
      # the branch's runs were read up to the limit: say so, rather than imply nothing older exists
      if [ "$total" -ge "$CI_FETCH" ]; then
        echo "  (only the newest $CI_FETCH runs of this branch were read)"
      fi
    fi
  done < <(printf '%s\n' "$LIVE")
fi
