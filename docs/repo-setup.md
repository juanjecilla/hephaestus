# Repository setup (owner steps)

These steps need the repository owner. None of them involves a secret; nothing here should be pasted into a file, issue or PR.

## 1. Enable Sourcery for the repository

In the GitHub app settings for the account that owns this repository, enable Sourcery for `hephaestus`. Sourcery reads the repository through its GitHub app, so the app must be granted access to this repo.

## 2. Main ruleset: require CodeRabbit approval and resolved conversations

Create a branch ruleset on `main` that requires the passing `CodeRabbit` status check and resolved review conversations before merge. GitHub does not enforce a CodeRabbit approval here: a bot review does not count toward `required_approving_review_count`, which stays `0`. The merge queue checks for a CodeRabbit `APPROVED` review before it merges, so that approval is enforced by the queue, not by GitHub.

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
        "required_approving_review_count": 0,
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
- The CodeRabbit approval is enforced as a required status check named `CodeRabbit`, bound to the app through `integration_id`. Confirm the check name the app actually posts on a test PR before relying on it.
- `required_approving_review_count` is `0` on purpose: the gate is the CodeRabbit check, not a human approval count. Raise it if you also want a human approval. A CodeRabbit review never counts toward this count, so the CodeRabbit approval is enforced by the merge queue, not by this ruleset.
- This file does not apply the ruleset. Run the command yourself after replacing the placeholders, and check the result under Settings > Rules.

## 3. CodeRabbit OSS limits

CodeRabbit's open-source plan limits are per developer and per repository, not per organisation. A busy queue can hit the review rate limit before it hits anything else; check the plan's current limits on CodeRabbit's site rather than assuming them from this file.
