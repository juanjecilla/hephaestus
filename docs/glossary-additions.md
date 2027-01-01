# Glossary additions: coderabbit-merge-queue

Created because `skills/coderabbit-merge-queue/GLOSSARY.md` does not exist on `origin/main`. Once that file exists, move these entries into it.

**Policy**: planned: the committed, per-repository file `.merge-queue/config.yml`. It would hold the required checks, the preflight checks, the round cap, the bot policy, the login allow-list and the protected paths. Not yet implemented: the file is not in the repository and the queue scripts do not load it. Distinct from the machine-local Profile.

**Round**: one CodeRabbit review that carries findings on a PR. `queue.sh` selects only reviews submitted after the PR's `start` timestamp, which it records just before it marks the PR ready and requests review. `extras/nextpr.sh` takes its `since` one minute before its request, and `extras/fullreview.sh` selects reviews after the `since` it is given, so a review submitted in that minute can be counted there. Planned: count rounds for the PR's whole lifetime, using only reviews that carry a Run ID.

**Strike**: a Stop that repeats a Family after a claimed fix. A Fix run that ends ready-to-restart with no change counts as a Strike too.

**Family**: one file or function flagged in two Rounds of the same PR.

**Fix run**: a run whose purpose is resolving a Stop's findings or a finding. It may end without a change, for example when the findings are already fixed or invalid; a Fix run that ends ready-to-restart with no change counts as a Strike (see **Strike**).

**Advice run**: a run that only asks for an opinion on a finding and changes nothing. An Advice run is not a Fix run, because its purpose is an opinion, not resolving findings.

**Lane**: the pre-review runs on the next queued drafts. A Lane never runs on the PR that is in the CodeRabbit slot.

**Preflight**: planned: a deterministic gate that runs before any review is requested, so a PR that fails it is not sent to CodeRabbit. Not yet enforced everywhere: `queue.sh` requests review before it checks required CI results, so a PR with failing required checks can still use a review.

**Inbox**: files under the run directory that ask a person to decide something.
