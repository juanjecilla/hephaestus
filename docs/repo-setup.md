# Repository setup (owner steps)

These steps need the repository owner. None of them involves a secret; nothing here should be pasted into a file, issue or PR.

## 1. Enable Sourcery for the repository

In the GitHub app settings for the account that owns this repository, enable Sourcery for `hephaestus`. Sourcery reads the repository through its GitHub app, so the app must be granted access to this repo.

## 2. Main ruleset: require the CodeRabbit check and resolved conversations

Create a branch ruleset on `main` that requires the passing `CodeRabbit` status check, one approving review and resolved review conversations before merge. GitHub enforces those three requirements. `required_approving_review_count` is `1`: GitHub sets the PR-wide `reviewDecision` only when a review is required, so with `0` it stays empty even after an approval, and `extras/fullreview.sh` and the queue's `reviewDecision` reads never see `APPROVED`. The approval can come from CodeRabbit or from a person, and the check alone no longer merges a PR. The check does not prove that a review happened (see the notes below). The merge queue merges on a CodeRabbit `APPROVED` review. When CodeRabbit's last review only commented, it merges on a PR-wide `APPROVED` review decision instead, which a human approval can also set. In that case the queue merges without a CodeRabbit approval.

`.coderabbit.yaml` sets `reviews.auto_approvals.enabled: true`, so CodeRabbit approves on its own once its required threads are resolved and its checks pass. Automatic approvals are off by default. While the key is absent or `false`, CodeRabbit answers an approve command with "Approval is disabled", and no review ever reaches `APPROVED`. Set only this key: the legacy `reviews.request_changes_workflow` is an alias for it, and CodeRabbit turns approvals off and reports a configuration error when the two disagree. Do not post `@coderabbitai approve` by hand: it is forbidden unless the owner authorises that one PR.

The silent-review path is a second case. When CodeRabbit completes a review without submitting one (a re-review that finds nothing new posts no review object), the queue reads the PR-wide `reviewDecision` directly and does not check whether CodeRabbit's last review was `COMMENTED`. That path also depends on a completion signal that is not verified: `queue.sh` reads a commit status with context `CodeRabbit` whose description says `completed`, but CodeRabbit's configuration reference says that on GitHub Cloud, with `reviews.review_progress` at its default `true`, it reports progress as a check run named `CodeRabbit` and posts that commit status only when the key is `false`. This repository does not set the key, so the queue may never see the completion status. Confirm on a test PR which signal is posted before relying on the silent path (tracked in #31).
`queue.sh` applies a zero-inline-comments check: any inline comment created since that PR's `start` timestamp blocks the merge. `start` is recorded per PR just before the PR is marked ready, so a comment added to a later PR before the queue reaches it is not counted. The review-state and inline-comment reads do not paginate, so they see only GitHub's default first page of 30 items: on a PR with more than 30 reviews or inline comments, a newer review or comment can be missed (tracked in #31). The unanswered-thread check before a resolve does paginate. The long-running `extras/fullqueue.sh` does not guarantee it. It runs `extras/fullreview.sh`, which merges on the PR-wide `APPROVED` decision without counting new inline comments, so a new thread that is resolved while the decision is `APPROVED` can merge. On `main` that is the current behaviour. PR #6 adds an unanswered-thread check to that path, but only before a resolve, not on the `APPROVED` branch. Tracked in #30.

The inline-comment guarantee holds only for the check made before the merge's required-checks wait. `queue.sh` counts inline comments once, then waits for required checks, then merges without counting again. A comment that arrives while checks are pending is not seen by that merge, and if its thread is already resolved, the ruleset's resolved-conversation rule may not block it either. Tracked in #32.

Placeholders to replace: `OWNER` (the account that owns the repo), `REPO` (`hephaestus`), and `APP_ID` (the numeric id of the CodeRabbit GitHub app; look it up with `gh api /apps/coderabbitai --jq .id`). Do not guess the id.

```bash
gh api --method POST repos/OWNER/REPO/rulesets --input - <<'JSON'
{
  "name": "main: CodeRabbit gate",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": { "include": ["refs/heads/main"], "exclude": [] }
  },
  "rules": [
    { "type": "pull_request",
      "parameters": {
        "required_approving_review_count": 1,
        "dismiss_stale_reviews_on_push": false,
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "required_review_thread_resolution": true
      }
    },
    { "type": "required_status_checks",
      "parameters": {
        "strict_required_status_checks_policy": true,
        "required_status_checks": [
          { "context": "CodeRabbit", "integration_id": APP_ID }
        ]
      }
    }
  ],
  "bypass_actors": []
}
JSON
```

Notes on the body:

- `required_review_thread_resolution: true` is the "resolved conversations" requirement.
- The `CodeRabbit` required status check is bound to the app through `integration_id`. GitHub enforces that check's pass result, not a CodeRabbit approval. Confirm the check name the app actually posts on a test PR before relying on it.
- What the `CodeRabbit` check proves: a completed review that finds nothing blocking passes it, and so does a review that errors, unless `reviews.fail_commit_status` is `true`. This repository sets it to `true`, so an errored review fails the check. A rate-limited review never fails it (CodeRabbit's schema). Whether a skipped review passes it was not verified, so do not rely on it either way. With the count at `1`, a PR also needs an approving review to merge, so a passing check alone is not enough, on direct merges as well as through the queue.
- Recovery after an errored review (not verified: confirm on a test PR before relying on it). An errored review fails the `CodeRabbit` check, and the ruleset then blocks the merge until a review passes it. Restarting with `extras/nextpr.sh` does not recover the PR: it stops on the failed required check (`CI failing before review (no review spent)`) before it posts `@coderabbitai full review`. `queue.sh` reads no check before it asks, so a restart posts a plain `@coderabbitai review` after `REQUEST_AFTER` minutes if no review has started, and that review can fail the check again. The sequence expected to work: post `@coderabbitai full review` on the PR by hand, wait until the `CodeRabbit` check passes on the head commit, then restart the queue from that PR. Whether a manual request re-runs an errored review is unverified. The restart path is tracked in #33.
- `required_approving_review_count` is `1`, and that is a policy choice the owner makes. The alternative is `0`: GitHub then requires no approval, leaves `reviewDecision` empty, and `extras/fullreview.sh` (which merges only on `reviewDecision == APPROVED`) stops every PR even after CodeRabbit approves. The queue's silent and `COMMENTED` fallbacks read the same field, so they cannot merge either. The cost of `1` is that CodeRabbit's approval counts toward it, per CodeRabbit's automatic-approvals docs ("CodeRabbit's approval counts toward your Git provider's required approvals"), and so does a human approval. A human approval also satisfies the queue's PR-wide fallback when CodeRabbit's last review only commented, so the queue would merge without a CodeRabbit approval. To keep the gate CodeRabbit-only, leave the count at `0` and change the scripts to read CodeRabbit's latest review state and commit instead of `reviewDecision`. That change is not made here. Confirm on a test PR that CodeRabbit's approval sets `reviewDecision` to `APPROVED` with the count at `1`, before relying on the queue. Either way the CodeRabbit-only limit covers queue merges only. No script checks a direct merge (the merge button or `gh pr merge`), so with the count at `0`, or with a human approval at `1`, a PR with a passing `CodeRabbit` check and no CodeRabbit approval can still merge by hand.
- This file does not apply the ruleset. Run the command yourself after replacing the placeholders, and check the result under Settings > Rules.

## 3. CodeRabbit OSS limits

CodeRabbit's open-source plan limits are per developer and per repository, not per organisation. A busy queue can hit the review rate limit before it hits anything else; check the plan's current limits on CodeRabbit's site rather than assuming them from this file.
