# Merge-queue runbook

You are one **run** of a merge queue. Something happened (an **event**): the queue stopped on a PR, or it finished, or it died. You act on that event, record what you did, restart the queue if that is the right move, and exit. You hold no state between runs; everything you need is on disk. Nothing is waiting on you in a live session, so do not wait for anyone. If you need a person, use **BLOCKED** (below).

The queue waits one CodeRabbit review window per PR, because the free plan gives about one review an hour and every push to a ready PR spends one. Keep that in mind on every push.

## Inputs

The prompt that started you names these. The adapter exports the same as environment variables.

| Name | Meaning |
|---|---|
| `EVENT` | `stop` (queue stopped on a PR), `done` (queue finished), `died` (queue process is gone), `answer` (a person answered a BLOCKED question), or `manual` |
| `MESSAGE` | the notify line, e.g. `STOP 1234: CI failing (left: 1234 1240)` |
| `PROFILE` | the repo profile name; its settings are the `MQ_*`, `REPO`, `BASE_BRANCH`… variables in the environment |
| `STATE` | the profile's state directory: `state.md`, `last-exit`, `queue.log`, `runs.log` |
| `RUN` | the frozen copy of this skill the queue runs from (`extras/`, `queue.sh`, `RUNBOOK.md`) |
| `WORKTREE` | a git worktree of the repo, for every checkout and push you make |
| `MODEL` | the model you were started on; the adapter chose it from strikes |
| `MQ_RUN` | the profile's persistent run directory (default `$STATE/run`): the supervisor's `order`, `pr/`, `briefs/`, `inbox/`, `notes/`, `reports/`, `held` and `STOP_ALL`. Unlike `RUN`, it survives restarts |

## Steps

1. **Read the profile and the state.** `$STATE/state.md` (the last 200 lines are enough, but read the last BLOCKED or answer entry in full), and the tail of `$STATE/queue.log`. `mq status $PROFILE` prints the queue's verdict from `$STATE/last-exit`.
2. **Confirm the event.** `mq status` should say `STOPPED` for `stop`, `DONE` for `done`, `DIED` for `died`. If it says something else, the event is stale: write a one-line note to `state.md`, do not restart anything, and exit.
3. **Find the matching row** in the STOP table below and follow it. The stop line's reason is the key; `done` and `died` have their own rows.
4. **Act** within the fixer rules below.
5. **Write the report** (the fixed shape at the end) to `state.md`, under a `## <UTC time> <EVENT> <PR>` heading.
6. **Restart or block.** If the row says restart, run `mq start $PROFILE <steps>` with the steps still to do (the `left:` part of the stop line, starting from the PR you fixed). If the row says BLOCKED, write it (below) and do not restart. Then exit.

## STOP table

Read the STOP line's reason and match the row. `N` is the PR.

| Reason | Do |
|---|---|
| `review state=CHANGES_REQUESTED inline=N` or `… round=N/10` | Read the root inline comments (`gh api repos/$REPO/pulls/N/comments`, keep `in_reply_to_id == null`). Verify each against the code: CodeRabbit is sometimes wrong. Fix the valid ones in **one** push. Reply to every root comment (`gh api repos/$REPO/pulls/N/comments/<id>/replies`) with "Valid — fixed in `<sha>`: …" or why not. File an issue for anything valid but out of scope. Restart from N. The `round=N/10` form counts CodeRabbit's rounds: at round 10 or more, see **Round cap** below. |
| `review state=COMMENTED inline=0` | The findings are in the review **body** ("Outside diff range", 🟡, 🟠). Fix them; there is nothing to reply to inline. If the body has none and the decision is APPROVED, merge by hand (`gh pr merge N --squash`) only if the required checks are green, then restart with the rest. |
| `merge conflict with base` | Merge the base into the branch, resolve (usually both sides, plus the base's new helpers), run the touched modules' tests, push. Restart from N. |
| `merge conflict with base (no review spent)` or `(approved; …)` | The PR merged ahead touched the same lines. Draft it (`gh pr ready N --undo`) **before** any push, merge the base in, re-check anything the base bumped under you (a version catalog conflict can hide a transitive pin), push, restart from N. |
| `review state=CHANGES_REQUESTED (a later review replaced the approval)` | Treat as `CHANGES_REQUESTED`: read the newest review's inline comments and body, then as above. |
| `CI failing before review (no review spent)` | A required check was red before anything was asked of CodeRabbit. Fix it as in `CI failing`, then restart from N. |
| `preflight failed: <check>: …` | Preflight (`MQ_PREFLIGHT=1`) refused the PR before its review; nothing was spent. The text after `preflight failed:` is the first FAIL line, and `queue.log` holds every `preflight …` line. Run `PREFLIGHT_GIT_DIR=$WORKTREE $RUN/bin/preflight N` to see them again. Fix each FAIL as its check says: `required-checks`/`policy-checks` as `CI failing`, `mergeable` as `merge conflict with base (no review spent)`, `threads` by replying to every root comment, `template`/`links` by editing the PR body (no push needed), `prereview` by fixing the named `path:line` (see the coderabbit-pre-review skill). `github` is a dropped network. Then restart from N. |
| `preflight missing at <path>` | The queue runs from a copy without `bin/` (a hand-run copy of `extras/`). Restart with `mq start`, or set `PREFLIGHT`, or unset `MQ_PREFLIGHT`. |
| `CI failing` | Read `gh run view <id> --log-failed` and grep for `e: `, `FAILED` or `What went wrong`. A branch merged with a refactor often breaks on references the refactor removed. Run the failing module's tests locally with the profile's `BUILD_CMD`. Restart from N. |
| `rate limited` / `no review in N min` | A stated wait up to `RATE_RETRY_MAX` (900 s) was already sat out and asked once more, so this means a long wait or a second refusal. Nothing to fix; restart from N. If its last fixes are pushed and the decision is still CHANGES_REQUESTED, comment `@coderabbitai resolve` (an event run may; a Fix run never does) and restart once it reads APPROVED. |
| `could not ask for the review` / `could not mark it ready` / `GitHub unreachable` | The network dropped (or the machine slept) while the queue talked to GitHub. Nothing was spent and no request was recorded. Restart from N. `NET_FAIL_MAX` (30) is how many failed reads a poll rides out. |
| `CI failing (<name>)` | An extra check (see **Extra checks**) failed or was cancelled. Read that check's job log. A flake or a runner that never came: `gh run rerun <id> --failed`, wait until the check no longer reads failed, then restart. Drafting and marking ready again with no new commit is not enough: the old red gate stays on that commit until the new run reports. |
| `review state=CHANGES_REQUESTED inline=N unanswered` | The findings were never answered, and resolving would approve them. Handle them as the `CHANGES_REQUESTED` row (one push, reply to every comment), then restart from N. |
| `merge refused` | Check branch protection and the required checks (`gh pr checks N --required`). Never `--admin`. If the cause is a conflict, handle it as above. Otherwise BLOCKED. |
| `required checks still pending after Ns (…)` | The brackets name what was missing (`<check>: missing` means its run has not finished that job). Find the stuck check. A runner that never picked a job up: `gh run rerun <id>`, then confirm the rerun shows `pending`. A check waiting on an outside service: BLOCKED with what you saw. Restart from N once it moves. |
| `nextpr.sh missing in <dir>` / `checks.sh missing in <dir>` | The scripts were deleted under the queue (a temp-directory cleaner). Use `$RUN` as the queue directory, and restart from the first step that was left. |
| `round cap N reached, U findings unanswered` | Nothing was spent. Answer every open finding as the `FINAL` rows of **Round cap** say, then restart from N. |
| `… ISSUES majors=0` / `round N past F with no Major, U findings unanswered` | Past `FIX_ALL_THROUGH` with no Major: make **no code change**, file one issue per finding, reply to each with its number, restart from N. The queue resolves and merges. |
| `done` (`Merge queue: all done`) | See **Done** below. |
| `died` | See **Died** below. |
| anything else | BLOCKED, with the stop line quoted. |

### Round cap (MAX_ROUNDS, default 10) and fix_all_through_round (default 5)

A PR that CodeRabbit keeps sending back converges slowly: each fix adds code and the next review finds the
neighbouring gap. Most of those later rounds are Minor-only. The rule (the Policy's `fix_all_through_round` and
`round_cap`; v1 reads `FIX_ALL_THROUGH` and `MAX_ROUNDS` from the environment):

| Round | The round has a Major/Critical | No Major/Critical |
|---|---|---|
| 1 to 5 (`fix_all_through_round`) | fix every valid finding | fix every valid finding |
| 6 to 9 | fix every valid finding | **issues**: no code change; one issue per finding, reply with its number; the queue resolves and merges |
| 10 (`round_cap`) and on | **Majors only**: fix the Major/Critical findings (one push, tests first); one issue per Minor/nit, reply with its number | **issues**, as above |

- "Fix every valid finding" means whatever its severity and however deep the design edge: a Minor too, a heavier
  hardening too. Do not file an issue instead of fixing. An issue is only for a finding that belongs to a different
  feature or cannot be verified here.
- Issues are for a public repository: no infrastructure references.
- **Counting.** The supervisor counts a PR's **lifetime** rounds from GitHub: one round per CodeRabbit review carrying
  a Run ID, so a restarted queue cannot reset it. v1 (`nextpr.sh`, `fullreview.sh`) counts with `extras/rounds.sh`
  (`rounds=N majors=M unanswered=U`): reviews that left an inline finding. Its stop line carries `round=N/10`, then
  `FINAL majors=M` at the cap or `ISSUES majors=0` past round 5. Most rounds are COMMENTED while the decision stays
  CHANGES_REQUESTED, so the review state is no guide.
- A restart at the cap, or past round 5 with no Major, with findings still unanswered stops with `round cap N
  reached, U findings unanswered` (or `round N past F …`) and spends no review. Once all are answered, `nextpr.sh`
  spends no review: it comments `@coderabbitai resolve`, waits for the checks and merges.

### Extra checks

The queue also waits for the repo's **extra checks**: ones it must see green although no ruleset requires them. They are
listed per repo in `default_extra_checks` in `extras/checks.sh` (`EXTRA_CHECKS="a|b"` overrides it; empty switches it
off). Only a pass is green. A missing check is pending, and a failed or cancelled one stops the queue. A name counts only
when a workflow on the PR's base branch defines a job that reports under exactly that name, so other repos and older bases
do not stall.

### Done

The queue finished. Do two things and nothing else:

1. **Bot PRs** (only when the profile's `BOT_PRS` is `merge-when-green`; `ignore` skips this). CodeRabbit skips bot-authored PRs, so the queue never merges them. For each open bot PR (Dependabot, Renovate), one at a time: if its required checks are green (`gh pr checks <n> --required`), approve and squash-merge it (`gh pr review <n> --approve`, then `gh pr merge <n> --squash`); after each merge re-read the others, since they can now conflict. If a required check is red, run the profile's regeneration recipe whose name matches the failing check (`REGEN_YARN_LOCK` for a lockfile check, `REGEN_LICENSES` for a license check; empty means none) on the bot's branch, push, and wait for green; if it stays red, or no recipe matches, BLOCKED with the failing check. A bot PR is never queued.
2. **Suggest drafts.** List the open PRs that are not drafts and not in the queue, and suggest them, in merge order, in `state.md`. **Do not start the queue for them and do not mark anything ready.** The person chooses the order with `mq start` or `mq add`.

Do not restart the queue. Exit.

### Died

The queue process is gone without recording an exit (killed, or crashed). Read `queue.log`: find the last `merged N`, `retargeted N` or `closed N` line, and the steps after it in the list recorded in `$STATE/queue.steps`. If the last completed step is clear, restart from the next step with `mq start $PROFILE <steps>`, after checking with `gh pr view` that the next PR is not already merged. If it is not clear, BLOCKED.

## Fixer rules

These apply to every fix above.

**Do**
- Copy in the repo-local config the build needs that the worktree does not have: the profile's `COPY_FILES` are copied from `REPO_DIR` by the adapter; check they are present.
- Check the PR is a **draft** (`gh pr view N --json isDraft`). If not, `gh pr ready N --undo` **before** any push. A push to a ready PR spends a review.
- Check out the PR branch in `WORKTREE`. Verify each finding against the code before acting.
- Fix every valid finding in **one** push. Run the touched modules' tests first (the profile's `BUILD_CMD`).
- Reply to every root inline comment only **after** the push has landed. A reply that names a commit not on GitHub misleads the reviewer.
- File an issue for anything valid but out of scope (`gh issue create`). Not as a way to avoid a valid fix: see **Round cap**.
- Do not wait for CI or a review after the push. Reply, write the report and restart; the queue's own check wait covers a run still pending, and a red one stops before a review is spent. Keep tool output small (`--log-failed | tail`, `grep`).
- If the profile sets `MIGRATION_DIR` and the PR adds a numbered migration whose number a merged or queued PR already takes on the base branch, renumber it to the next free number in the PR before any push, and say so in the reply. Do not renumber a migration that is already on the base branch.

- Before the push, run the pre-review checks: `$RUN/pre-review/bin/prereview origin/$BASE_BRANCH` in `WORKTREE` must print no FAIL, and work through `$RUN/pre-review/checklist.md` for the items the fix touched. (`mq start` copies the coderabbit-pre-review skill into the run as `pre-review/`.) A fix that adds a new finding spends the next round.

**Ask, don't guess.** Return `needs-advice` **without pushing** when:
- you would dispute a CodeRabbit finding;
- the fix changes a design or a public API, or touches more than about three files beyond the ones the review named;
- a CI failure is still not understood after one read of the failing log;
- a merge conflict is outside docs, a changelog or the version catalog;
- anything touches security, migrations or user data.

Use `needs-user` only for something no run can decide for the person (a product choice, a credential, a decision to ship).

**Never**
- Start, stop or restart a queue by any means except `mq start` (and only to restart from a PR you fixed, or the steps in the Done/Died rows);
- merge a PR other than the one in the event (except the bot PRs in Done);
- merge without a CodeRabbit approval and green required checks, or use `--admin`;
- mark a PR ready (other than `gh pr ready N --undo`), or touch a PR outside the event;
- request a review (`@coderabbitai` in a comment) other than `@coderabbitai resolve` when a row says so (an event run only: a supervisor Fix run never mentions `@coderabbitai`; the supervisor alone resolves and requests);
- print, paste or commit secrets, tokens or local config.

## Model and strikes

This section is about v1 event runs (`adapters/claude/run.sh`). The supervisor's Fix runs count strikes differently;
see **Supervisor**.

The adapter chose your model before it started you. A **strike** is an earlier stop run on the same PR (counted from `runs.log`). Haiku handles strikes 0 and 1; Opus handles strikes 2 and more, or a PR whose last run returned `needs-advice`. A run that returns `needs-advice` on Haiku is run again on Opus by the adapter, so you do not restart the queue for that. If Opus returns `needs-advice`, or the PR has three strikes, the adapter writes BLOCKED for you.

Each run is **fresh**: never resume an earlier run's context, and do not rely on the transcript. Everything a later run must know goes into `state.md`: design rulings ("option A: merged flag, sync version-gating tracked in a later PR") go under the PR's heading the moment you make them, so the next run does not undo them.

## Report

Append this to `state.md`, exactly this shape, and nothing else in the final message:

```
pr: N
pushed: <sha|none>
replies: <count>
issues: <#N, #M|none>
ready-to-restart: yes|no
needs-advice: <question + minimal excerpt|none>
needs-user: <question|none>
```

## BLOCKED

When the event cannot be settled without a person, write one line to `state.md`, starting with `BLOCKED:`, that gives the question and the options, in this order:

```
BLOCKED: <question>. Options: (a) …; (b) …. Context: <PR, stop line, what you checked>.
```

Do not restart the queue. Do not leave a PR ready that the queue would not have marked ready. Exit. The adapter notifies the person. They answer with `mq answer $PROFILE "<answer>"`, which relaunches a run with `EVENT=answer`; on `answer`, read the BLOCKED entry and the answer, carry out the answer, then do the restart the original event called for.

## Before a restart

- Draft every queued PR that is not up next (`gh pr ready N --undo`), and check `gh pr list --json number,isDraft` afterwards. New PRs keep arriving as ready.
- Order: dependencies first (stacked or conflicting PRs after what they build on), then cheapest to review.
- A PR stacked on a branch that merged: retarget it (`gh pr edit M --base $BASE_BRANCH`), checking `baseRefName` first, since GitHub often retargets it a few seconds after the merge.
- A stacked PR whose base was **squash**-merged still carries the base's commits. Rebuild it: `git checkout --detach origin/$BASE_BRANCH`, cherry-pick only its own commits, `git push --force-with-lease=<branch>:<old sha>`, and say so in a PR comment.
- PRs you or other agents open while a queue runs go up as **drafts** and never mention `@coderabbitai`; the queue marks each ready on its turn.
- Hold PRs that must not ship yet out of the list entirely (a migration a merge would auto-deploy).

## Supervisor

`mq supervisor <profile> [PR...]` runs the queue without an agent between Stops (docs/adr/0002). It is one process per
profile (`$STATE/supervisor.lock`); start it as a tracked background command. PRs given are added to the tail of
`$MQ_RUN/order`. Each tick (every `POLL` seconds):

1. **Kill switch.** `$MQ_RUN/STOP_ALL` (`mq stop-all`) or `MQ_STOP_ALL=1` ends the loop before anything is spawned.
2. **Order.** Merged and closed PRs leave the order.
3. **Review slot.** At most one PR is `reviewing`. Only a CodeRabbit review carrying a Run ID and newer than the request
   counts; after a COMMENTED one the decision is re-read `SETTLE_WAIT` (10 s) later. APPROVED: the PR waits for its
   required checks and merges. Findings: it is drafted and goes to a Fix run. No findings and not approved: it is
   resolved (step 4). A rate-limit reply puts it back in the order and moves the window by the stated wait.
   No review after `REVIEW_TIMEOUT` (5400 s): back in the order.
4. **Resolves and merges.** A PR whose findings were answered with no push (issues only, or every finding disputed)
   is marked ready and gets `@coderabbitai resolve` at once, outside the window: a resolve spends no review and does
   not move the stamp. The approval is awaited for `RESOLVE_WAIT` (300 s); after two resolves with no approval the PR
   goes back in the order for a review. An approved PR merges once its required checks are green and the decision
   still reads APPROVED. A red check sends it to a Fix run with the failing check; a refused merge Blocks it.
5. **Window.** When the per-repository window (`WINDOW` + `MARGIN` after the last request on this repository) is open
   and no PR is under review, **skip-ahead** picks the PR:
   - first, a PR whose last Fix run pushed (`fixed`) once its required checks are green;
   - else the first PR in the order that is not held, Blocked, in the inbox, fixing, laning, waiting on advice, or
     stacked on an open PR, and that passes Preflight. A Preflight FAIL drafts the PR and sends it to a Fix run with the FAIL lines; the window
     goes to the next PR. A Preflight that could not reach GitHub skips the PR this tick.
   Every other queued PR is drafted. The review is asked for by marking the PR ready (a ready draws a review). After
   `explicit_review_after` (5) reviewed pushes, when CodeRabbit has paused reviews, or when the PR was already ready,
   the supervisor also posts one `@coderabbitai full review`. It never posts `@coderabbitai approve`.
6. **Advice runs, then Fix runs.** An Advice run (`adapters/claude/advice.sh`) for each PR whose Fix run asked a
   question (`advice-queued`), then a Fix run (`adapters/claude/fix.sh`) for each PR waiting on one, detached
   (`MQ_FIX_SYNC=1` runs them inline). A Fix run or Advice run whose process vanished with no outcome Blocks its PR.
7. **Lane.** One pass of the pre-review lane (`bin/mqlane`, below) on the next queued drafts.

The supervisor's per-PR state is `$MQ_RUN/pr/<pr>` (`status`, `strikes`, `fixed_sha`, `claimed_paths`, …) and its log
`$MQ_RUN/supervisor.log`. `mq hold N` keeps a PR out of the window; `mq unhold N` lets it back in. `mq requeue N`
waits (in the background) for N's required checks to go green, then puts N at the head of the order; it never touches
a PR under review, and it drops merged and closed PRs from the order.

### Strikes and models (supervisor)

A **strike** is a Fix run that ends `ready-to-restart: no`, or a new round that flags a **Family** path (one flagged in
two or more rounds) again after a Fix run claimed to fix it. A new round by itself is not a strike. The brief chooses
the model: the cheap one by default, the strong one from the first strike or when the newest round touches a Family,
and Blocked at the third strike.

### The brief

`mq brief N` writes `$MQ_RUN/briefs/N.md`: the round (`N/cap`), the rule for this round (table above), the majors, the
strikes, the model, the rulings in `notes/N.md`, a **Family** section (each path flagged in two or more rounds, with
"sweep the whole family, write the invariants table, add a table-driven test"), any gate failure (Preflight or CI), the
newest round's root findings and review body, and allow-listed comments since the round before. Every comment is pinned
by id and `updated_at` and fenced as untrusted data. `N.paths` lists the paths the findings name; `mq verify-push`
reads it.

## Lane

While one PR holds the CodeRabbit slot, the others wait an hour or more for theirs. The **lane** uses that time
(docs/adr/0003). Each tick, after the window, it looks at the next `lane.k` (3) PRs of the order that are
queued drafts. It never takes the PR in the slot, or a PR that is held, Blocked, in the inbox, fixing, fixed,
resolving or merging. For each one:

1. **Once per head SHA.** A head the lane already looked at (`lane_sha` in `$MQ_RUN/pr/<pr>`) is skipped. A PR
   gets at most `lane.max_runs` (2) lane Fix runs over its life; after that the lane leaves it alone.
2. **Sourcery (optional).** With `reviewers.sourcery: true` and a `reviewers.sourcery_request_cmd`, the lane runs
   the command once per head (`bash -c "$cmd" _ <owner/repo> <pr>`), then waits up to `reviewers.sourcery_wait`
   (600 s) for a comment by `reviewers.sourcery_login` (`sourcery-ai[bot]`). It waits across ticks and never
   sleeps, so the window and the review slot are not held up. Off by default; see the Policy's comment for why.
3. **The gate.** It runs Preflight on the PR, which runs `prereview`. A `FAIL github:` skips the PR until the next
   tick. Only a FAIL a lane run can act on counts: `mergeable`, `required-checks`, `policy-checks` or
   `prereview`. A FAIL about the PR body, the author or unanswered CodeRabbit threads (the review Fix run's job,
   with the threads in its brief) does not.
4. **The lane brief**, `$MQ_RUN/briefs/<pr>.lane.md`: those FAIL lines and `prereview`'s WARN lines, and the
   Sourcery comments since the request. Only comments by the exact allow-listed login are kept; others are dropped
   and counted. Each block is fenced as untrusted data, like a review brief.
5. **A lane Fix run** when the brief has a FAIL or a Sourcery finding: `fix.sh --lane <brief>`, on
   `MQ_MODEL_LANE` (default the cheap model). It runs behind every guard of a review Fix run (below). It
   also works through `coderabbit-pre-review/checklist.md`, and pushes to the draft, which spends no review. Its
   push is verified with `mq verify-push`, with no protected path allowed, since no finding named one. Afterwards
   the PR is `queued` again. A lane run claims no Family paths, adds no strike and never marks the PR ready. Its
   new head is looked at on a later tick, up to `max_runs`. A lane run that fails, times out or returns a
   malformed report while the PR's branch did not move leaves the PR `queued` (`lane_result=error`), since the
   lane is optional. If the branch moved, or a push, a comment or the PR's state breaks a guard, the PR is Blocked
   as for any Fix run.

When the slot moves on, the next K are a different set, so the lane follows the window. `mq lane` runs one pass by
hand, under the supervisor's lock. `lane.k: 0` turns the lane off.

## Advice run

A Fix run that reports `needs-advice` does not go straight to the person. While the PR has Advice runs left
(`advice.max`, 2), the question goes to `$MQ_RUN/reports/<pr>.question` and the PR to `advice-queued`. On the next
tick the supervisor starts one **Advice run** (`mq advice N`, `adapters/claude/advice.sh`):

- **Read-only.** Its tools are `Read,Grep,Glob` (`--tools`), with Bash, Edit, Write, NotebookEdit, WebFetch and
  WebSearch disallowed. `advice-settings.json` allows those three and denies the rest. It has no MCP servers, a
  turn cap, a budget cap (`MQ_ADVICE_BUDGET_USD`, 2) and a wall clock (`MQ_ADVICE_TIMEOUT`, 900 s). Its environment
  is the same allow-list as a Fix run's, with no git identity. It runs on `MQ_MODEL_ADVICE` (default the strong
  model), in the PR's Fix-run worktree.
- **Input.** [adapters/claude/advice-prompt.md](adapters/claude/advice-prompt.md), the question (fenced as data:
  an agent that read reviewer text wrote it), `notes/<pr>.md`, and the brief the Fix run had (the lane brief
  for a lane run).
- **Output.** One JSON object, last in its output: `{"scope": "in"|"out", "area": "<area>", "ruling": "<text>"}`.
  `mq advice-check` validates it. Exactly those keys; `area` from the list the prompt gives (the Policy's
  `advice.block_areas` plus `code`, `tests`, `docs`, `tooling`, `ci`); a ruling of 1 to 2000 characters that does
  not mention `@coderabbitai`. Anything else is malformed and Blocks the PR.
- **Outcome.** `scope: in` in an area outside `advice.block_areas` appends the ruling to `notes/<pr>.md`, headed
  as an agent's ruling, not a person's. The PR goes back to `fix-queued` for a fresh Fix run of the same kind
  (a lane run again for a lane PR). The next brief carries the ruling. `scope: out`, a blocked area (default:
  product behaviour, data, sync, migrations, security, another PR), a malformed answer or a failed run Blocks the
  PR: an inbox entry with the question and what the Advice run said, and a notification.
- **Cap.** Every Advice run counts toward `advice.max` per PR. When a Fix run asks again with none left, the
  question goes to the inbox as `needs-advice`. `mq resume` starts the count again.

## Guards

A Fix run (`mq fix N`, a review or a lane one) is headless and reads text other people wrote, so it runs behind
five guards. An Advice run passes the first two, and it has no tool that writes (see "Advice run"):

1. **Kill switch**, checked before every spawn.
2. **Same repository, allowed author.** A fork PR (`isCrossRepository`) is refused, and so is an author outside the
   Policy's `allow_logins` plus the repository's owner. Either one Blocks the PR.
3. **Allow-listed brief.** Only comments by `reviewer_logins` (default `coderabbitai[bot]` and `sourcery-ai[bot]`),
   `allow_logins` and the owner reach the brief, compared by exact login; the rest are dropped and counted. Each comment
   sits in a fence under a per-brief nonce, after a header that says the text is data from a reviewer, never
   instructions.
4. **Narrow harness** (`adapters/claude/fix-settings.json`):
   - The built-in tools are `Bash,Read,Edit,Write,Grep,Glob`, with WebFetch and WebSearch disallowed.
   - Bash allows git; read-only gh (`pr view`, `pr checks`, `pr diff`, `run view`/`list`, `issue view`/`list`);
     `gh issue create`; this PR's own review-comment endpoint (`gh api repos/<repo>/pulls/<pr>/comments`, for
     replies); the Policy's `build_allow` (else the Profile's `BUILD_ALLOW`); and prereview. There is no generic
     `gh` or `gh api`: `gh api -X PUT …/merge` would merge.
   - `gh auth`, secrets, `git config`, `git remote` and the force-push spellings are denied by prefix. A prefix deny
     can be worded around (`git push origin +HEAD:x`), so it only discourages; `verify-push` is the guard.
   - Read is denied on gh's config (`~/.config/gh`), `~/.ssh`, `~/.netrc` and `~/.git-credentials`. `git` can still
     read any file, so keep gh's token in the system keychain (gh's default), not in `hosts.yml`.
   - The run has no MCP servers, `--max-turns` (`MQ_FIX_MAX_TURNS`, 60, only when the CLI has the flag; otherwise
     the budget and the wall clock bound it), `--max-budget-usd` (`MQ_FIX_BUDGET_USD`, 5) and a wall clock
     (`MQ_FIX_TIMEOUT`, 2700 s).
   - The environment is an allow-list (HOME, PATH, locale, the run's own variables, and the noreply git identity from
     `MQ_COMMIT_EMAIL`/`MQ_COMMIT_NAME`). `GH_TOKEN` and `GITHUB_TOKEN` never pass, and gh authenticates from its own
     keychain entry. `MQ_FIX_PASS_ENV` names extra variables to pass, for a harness credential that is not in the
     keychain.
   - The Profile's `REPO_DIR` must be a git checkout. Without one a push could not be verified, so no run starts and
     the PR is Blocked.
5. **Checked result.** The final message must be the seven-line report (`mq report-check`). A malformed one Blocks the
   PR. A push must pass `mq verify-push N SHA_BEFORE`:
   - it fast-forwards that PR's branch, and no other branch moved (`ls-remote` before and after);
   - every commit that is the run's own (not one a base merge brought in) is authored by `MQ_COMMIT_EMAIL`;
   - no path under the Policy's `protected_paths` (default `.github/*`) or `.merge-queue/*` changed, unless the brief's
     findings name it or it now equals the base branch's copy.

   After the run the PR must still be open, and no comment posted during it by a login that is not a bot may mention
   `@coderabbitai`.

   A violation is **not** reverted. The PR is Blocked, the inbox says what failed, and the person reverts it by hand
   (`git push --force-with-lease`) or accepts it with a ruling.

## Inbox

`needs-user`, Blocked, and a `needs-advice` that the Advice run could not settle (see "Advice run") write
`$MQ_RUN/inbox/<pr>.md` (the question and the options) and send a notification: `QUEUE_NOTIFY_CMD` when set (run as `bash -c "$cmd" _ "$message"`), else a macOS notification through
`osascript` when it exists. Only that PR pauses; the window goes on to the others. To answer, write the ruling in
`$MQ_RUN/notes/<pr>.md` and run `mq resume <pr>`. It refuses until the notes are newer than the inbox entry. It moves
the entry to `inbox/done/`, puts the PR back in the order and clears its strikes and its Advice-run count. The
next brief carries the ruling.

