# Glossary additions: coderabbit-merge-queue

Created because `skills/coderabbit-merge-queue/GLOSSARY.md` does not exist on `origin/main`. Once that file exists, move these entries into it.

**Policy**: planned: the committed, per-repository file `.merge-queue/config.yml`. It would hold the required checks, the preflight checks, the round cap, the bot policy, the login allow-list and the protected paths. Not yet implemented: the file is not in the repository and the queue scripts do not load it. Distinct from the machine-local Profile.

**Round**: one CodeRabbit review that carries findings on a PR. `queue.sh` selects only reviews submitted after the PR's `start` timestamp, which it records just before it marks the PR ready and requests review. `extras/nextpr.sh` takes its `since` one minute before its request, and `extras/fullreview.sh` selects reviews after the `since` it is given, so a review submitted in that minute can be counted there. Planned: count rounds for the PR's whole lifetime, using only reviews that carry a Run ID.

**Strike**: an earlier Stop on the same PR that started a Run (a Stop Blocked without a Run is no strike). The first and second Stops run on the cheap model (the second has one strike); the third (two strikes) runs on the strong model. The adapter in PR #6 counts them; `queue.sh` does not. Planned, not yet implemented: counting a Stop that repeats a Family after a claimed fix, and a Fix run that ends ready-to-restart with no change counting as a Strike. The queue scripts do not track Families or those Strikes.

**Family**: planned: one file or function flagged in two Rounds of the same PR. Not yet implemented: no queue script tracks Families.

**Fix run**: a run whose purpose is resolving a Stop's findings or a finding. It may end without a change, for example when the findings are already fixed or invalid. Planned: a Fix run that ends ready-to-restart with no change counting as a Strike (see **Strike**); not yet implemented.

**Advice run**: planned: a run that only asks for an opinion on a finding and changes nothing. Not yet implemented as a run type: today a run that needs an opinion returns `needs-advice` as an outcome of a Fix run, and the adapter retries it on the strong model. An Advice run is not a Fix run, because its purpose is an opinion, not resolving findings.

**Lane**: planned: the pre-review runs on the next queued drafts. A Lane never runs on the PR that is in the CodeRabbit slot. Not yet implemented: no queue script or run starts a Lane.

**Preflight**: planned: a deterministic gate that runs before any review is requested, so a PR that fails it is not sent to CodeRabbit. Not yet enforced everywhere: `queue.sh` requests review before it checks required CI results, so a PR with failing required checks can still use a review.

**Inbox**: planned: files under the run directory that ask a person to decide something. Not yet implemented: no run directory or decision file exists, and the queue scripts only print `STOP <pr>: <reason>` lines. Until it exists, a person reads the queue output and follows the stop instructions in `skills/coderabbit-merge-queue/SKILL.md`.
