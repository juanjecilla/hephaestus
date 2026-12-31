# Glossary additions: coderabbit-merge-queue

Created because `skills/coderabbit-merge-queue/GLOSSARY.md` does not exist on `origin/main`. Once that file exists, move these entries into it.

**Policy**: the committed, per-repository file `.merge-queue/config.yml`. It holds the required checks, the preflight checks, the round cap, the bot policy, the login allow-list and the protected paths. It travels with the repository, so every machine and every person applies the same rules. Distinct from the machine-local Profile.

**Round**: one CodeRabbit review that carries findings on a PR. Rounds are counted for the PR's whole lifetime, using only reviews that carry a Run ID.

**Strike**: a Stop that repeats a Family after a claimed fix. A Fix run that ends ready-to-restart with no change counts as a Strike too.

**Family**: one file or function flagged in two Rounds of the same PR.

**Fix run**: a run that changes the PR's code in response to a Stop or a finding.

**Advice run**: a run that only asks for an opinion on a finding and changes nothing.

**Lane**: the pre-review runs on the next queued drafts. A Lane never runs on the PR that is in the CodeRabbit slot.

**Preflight**: a deterministic gate that runs before any review is requested. A PR that fails Preflight is not sent to CodeRabbit.

**Inbox**: files under the run directory that ask a person to decide something.
