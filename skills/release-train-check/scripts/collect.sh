#!/usr/bin/env bash
# Collect the facts for a release-train check from GitHub, read-only.
# Usage: collect.sh [N_RUNS]   (run inside the repo; needs gh, jq)
# Workflow file names are overridable for repos that name them differently:
#   TRAIN_WF PROMOTE_WF RC_WF RELEASE_WF RAMP_WF  (defaults: release-train.yml ...)
set -uo pipefail
N="${1:-5}"
TRAIN_WF="${TRAIN_WF:-release-train.yml}"
PROMOTE_WF="${PROMOTE_WF:-release-promote.yml}"
RC_WF="${RC_WF:-release-rc.yml}"
RELEASE_WF="${RELEASE_WF:-release.yml}"
RAMP_WF="${RAMP_WF:-play-rollout-ramp.yml}"

runs() { # workflow, branch-filter (jq regex, optional)
  echo "## $1"
  gh run list --workflow "$1" --limit "$N" \
    --json databaseId,createdAt,event,headBranch,status,conclusion,displayTitle 2>/dev/null |
    jq -r --arg re "${2:-.}" '.[] | select(.headBranch|test($re))
      | "\(.databaseId) \(.createdAt) \(.event) \(.headBranch) \(.status)/\(.conclusion) \(.displayTitle)"' ||
    echo "(workflow not found)"
}

runs "$TRAIN_WF"
# RC runs also fire on ordinary feature branches that edit the workflow; only release/hotfix count
runs "$RC_WF" '^(release|hotfix)/'
runs "$PROMOTE_WF"
runs "$RELEASE_WF"
runs "$RAMP_WF"

echo "## release issues (state = in flight if open)"
gh issue list --state all --search 'Release in:title' --limit 30 \
  --json number,title,state --jq '[.[]|select(.title|test("^Release [0-9]"))][:6][]|"#\(.number) \(.state) \(.title)"'

echo "## open release-blocker issues/PRs"
{ gh issue list --label release-blocker --json number,title --jq '.[]|"issue #\(.number) \(.title)"'
  gh pr list --label release-blocker --json number,title --jq '.[]|"pr #\(.number) \(.title)"'; } 2>/dev/null

echo "## open PRs into release/* or hotfix/*"
gh pr list --json number,title,baseRefName \
  --jq '.[]|select(.baseRefName|test("^(release|hotfix)/"))|"#\(.number) \(.baseRefName) \(.title)"'

echo "## back-merge PRs"
gh pr list --state all --search 'back-merge in:title' --limit 3 \
  --json number,state,headRefName,mergedAt --jq '.[]|"#\(.number) \(.state) \(.headRefName) \(.mergedAt)"'

echo "## main commits not in develop (want 0)"
git fetch -q origin main develop 2>/dev/null
git rev-list --count origin/develop..origin/main 2>/dev/null || echo "(no main/develop)"

echo "## GitHub releases"
gh release list --limit 5
echo
echo "## live release branches: head vs CI"
for b in $(git ls-remote --heads origin 'release/*' 'hotfix/*' | sed 's#.*refs/heads/##'); do
  sha=$(git ls-remote origin "refs/heads/$b" | cut -c1-8)
  gh run list --branch "$b" --limit 3 --json headSha,status,conclusion,workflowName \
    --jq ".[]|\"$b $sha run@\(.headSha[0:8]) \(.workflowName) \(.status)/\(.conclusion)\""
done
