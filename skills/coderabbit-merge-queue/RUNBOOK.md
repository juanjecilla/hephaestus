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
| `STATE` | the profile's state directory: `state.md`, `last-exit`, `queue.log`, `queue.steps`, `runs.log`, `notify.log`, and `restart.steps`, the one file you write to restart the queue (step 6) |
| `RUN` | the frozen copy of this skill the queue runs from (`extras/`, `queue.sh`, `RUNBOOK.md`) |
| `WORKTREE` | a git worktree of the repo, for every checkout and push you make |
| `MODEL` | the model you were started on; the adapter chose it from strikes |

## Steps

1. **Read the profile and the state.** `$STATE/state.md` (the last 200 lines are enough, but read the last BLOCKED or answer entry in full), and `$STATE/queue.log` from its last `--- mq queue` line (each start appends one; what comes before it belongs to earlier queues). `mq status $PROFILE` prints the queue's verdict from `$STATE/last-exit`, its stop line, and the steps this queue has left.
2. **Confirm the event is the current one.** A notification can arrive late, after another queue started or stopped somewhere else, so match its identity, not only its kind:
   - `stop`: `mq status` says `STOPPED`, and the whole MESSAGE is its stop line followed by `(left: <steps>)` with exactly the steps of its `left:` line: same PR, same reason and same steps left. A queue started later with other steps can stop on the same PR for the same reason; its record then names other steps, and the old event is stale.
   - `done`: `DONE`. `died`: `DIED`, with the pid the MESSAGE names.
   - `answer`: the last `BLOCKED:` line in `state.md` is followed by the answer and by no later run heading. The event it answers is the `MESSAGE:` under the run heading just above that `BLOCKED:` line; confirm *that* event against the record by the same rule as above, steps left included, then act on it with the answer.
   - `manual`: nothing to match; read the state and decide from it.

   If it does not match, the event is stale: append one line starting `STALE:` to `state.md` (what the event said and what the record says), restart nothing, and exit. The `STALE:` line stands in for the report.
3. **Find the matching row** in the STOP table below and follow it. The stop line's reason is the key; `done` and `died` have their own rows. The reasons are the ones the queue scripts print; a reason may carry a suffix the row does not show (`inline=N`, `(full review)`).
4. **Act** within the fixer rules below.
5. **Write the report** (the fixed shape at the end) to `state.md`, under a `## <UTC time> <EVENT> <PR>` heading.
6. **Restart or block.** You never start the queue yourself (`mq status` is the only `mq` command you may run). If the row says restart, **propose** it: write the steps the row names to `$STATE/restart.steps`, one step per line (`N`, `base:N` or `close:N:M`), taken from the record's `left:` list as `mq status` prints it (step 2 made sure the MESSAGE carries the same list): usually from the PR you fixed, or the steps after one that turned out closed or done. Your report must then say `ready-to-restart: yes`. After you exit, the adapter starts the queue with exactly those steps (`mq start`), and only if you exited successfully, your report says `ready-to-restart: yes`, the queue's record is still the one you started on, no queue is running, and, on a `stop` or `died` event, every step is one the queue had left; on a `done` event it starts nothing. A run that times out, fails, blocks or returns needs-advice starts nothing, whatever it wrote. If no step is left to restart with (the last one turned out closed, retargeted or already merged), write no `restart.steps`: the queue's work is finished, so follow **Done** below instead, and say so in the report. If the row says BLOCKED, write it (below) and no `restart.steps`. Then exit.

## STOP table

Read the STOP line's reason and match the row. `N` is the PR.

| Reason | Do |
|---|---|
| `review state=CHANGES_REQUESTED inline=N`, or `review state=CHANGES_REQUESTED` with no count or with `round=N/10` (`fullreview.sh` prints no count) | Read both sources, every page of each, as **Reading the findings** below says: the root inline comments and the newest CodeRabbit review's body (its "Outside diff range" and nitpick sections hold findings with no inline comment). A read that failed is unknown, never "no finding". Verify each against the code: CodeRabbit is sometimes wrong. Fix the valid ones, inline and body, in **one** push. Reply to every root comment (`gh api repos/$REPO/pulls/N/comments/<id>/replies`) with "Valid — fixed in `<sha>`: …" or why not. File an issue for anything valid but out of scope. Restart from N. The `round=N/10` form counts CodeRabbit's rounds: at round 10 or more, see **Round cap** below. |
| `review state=COMMENTED inline=0` | The findings are in the review **body** ("Outside diff range", 🟡, 🟠); read the newest CodeRabbit review's body as **Reading the findings** says. Fix them in **one** push; there is nothing to reply to inline. Restart from N. If the body has none and the decision is APPROVED, merge by hand (`gh pr merge N --squash`) only if the required checks are green, then restart with the rest. |
| `review state=COMMENTED` (no count) | Read both, as **Reading the findings** says: the root inline comments that have no reply, and the newest CodeRabbit review's body. Inline ones as in `CHANGES_REQUESTED`; body ones as in the row above. Fix them all in **one** push, then restart from N, whether the findings were inline, in the body or both. |
| `merge conflict with base` | Merge the base into the branch, resolve (usually both sides, plus the base's new helpers), run the touched modules' tests, push. Restart from N. |
| `merge conflict with base (no review spent)` or `(approved; …)` | The PR merged ahead touched the same lines. Draft it (`gh pr ready N --undo`) **before** any push, merge the base in, re-check anything the base bumped under you (a version catalog conflict can hide a transitive pin), push, restart from N. |
| `review state=CHANGES_REQUESTED (a later review replaced the approval)` | Treat as `CHANGES_REQUESTED`: read the newest review's inline comments and body (**Reading the findings**), then as above. |
| `CI failing before review (no review spent)` | A required check was red before anything was asked of CodeRabbit. Fix it as in `CI failing`, then restart from N. |
| `CI failing` | Read `gh run view <id> --log-failed` and grep for compile errors (`e:` followed by a space), `FAILED` or `What went wrong`. A branch merged with a refactor often breaks on references the refactor removed. Fix the cause, run the failing module's tests locally with the profile's `BUILD_CMD` until they pass, and push the fix once under the fixer rules (draft first). Then restart from N. A failure the PR did not cause (a flaky test, a runner or network error in the log): push nothing, rerun the failed jobs (`gh run rerun <id> --failed`), confirm the rerun shows `pending`, and restart from N. Never restart a PR whose failing check is neither fixed nor rerun: it stops again and costs a strike. |
| `rate limited`, `rate limited (full review)`, `no review in N min` or `no full review in N polls` | A stated wait up to `RATE_RETRY_MAX` (900 s) was already sat out and asked once more, so this means a long wait or a second refusal. Nothing to fix. Restart from N. If the decision is still CHANGES_REQUESTED, a pushed fix does not prove every finding was handled, and `@coderabbitai resolve` would approve whatever is left. Before you comment it, run the check in **Before a resolve** below; if it finds anything, handle it as the `CHANGES_REQUESTED` row (verify, fix, one push, reply to every comment), never `resolve`. Only when it finds nothing, comment `@coderabbitai resolve` and restart once it reads APPROVED. |
| `could not ask for the review` / `could not mark it ready` / `GitHub unreachable` | The network dropped (or the machine slept) while the queue talked to GitHub. Nothing was spent and no request was recorded. Restart from N. `NET_FAIL_MAX` (30) is how many failed reads a poll rides out. |
| `CI failing (<name>)` | An extra check (see **Extra checks**) failed or was cancelled. Read that check's job log. A flake or a runner that never came: `gh run rerun <id> --failed`, wait until the check no longer reads failed, then restart. Drafting and marking ready again with no new commit is not enough: the old red gate stays on that commit until the new run reports. |
| `review state=CHANGES_REQUESTED inline=N unanswered` | The queue's own resolve (`queue.sh`, or `fullreview.sh` after "Full review finished" with no new review) refused: the findings were never answered, and resolving would approve them. Handle them as the `CHANGES_REQUESTED` row (one push, reply to every comment), then restart from N. |
| `could not count unanswered review comments` | The queue was about to resolve, but its comments request failed, so it resolved nothing. Run the count in **Before a resolve** yourself. If it works, handle the PR as that section says (findings left: the `CHANGES_REQUESTED` row; none: restart from N). If the request keeps failing (auth, rate limit, outage), BLOCKED with its error. |
| `merge refused` | Check branch protection and the required checks (`gh pr checks N --required`). Never `--admin`. If the cause is a conflict, handle it as above. Otherwise BLOCKED. |
| `required checks still pending after Ns (…)` | The brackets name what was missing (`<check>: missing` means its run has not finished that job). Find the stuck check. A runner that never picked a job up: `gh run rerun <id>`, then confirm the rerun shows `pending`. A check waiting on an outside service: BLOCKED with what you saw. Restart from N once it moves. |
| `could not retarget onto <base>` | Check `gh pr view N --json baseRefName,state`. Already on the base: restart from the step after it. A base branch that still exists and an edit that keeps failing: BLOCKED with the error. |
| `could not close (superseded by #M)` | Check `gh pr view N --json state`. Already closed: restart from the step after it. Otherwise BLOCKED with what `gh pr close` said. |
| `closed without merging` | Someone closed N. Restart with the steps after it (leave N out) and say so in the report. |
| `worker died without a stop line` | `fullqueue.sh` prints this for N when the worker running N (`chain.sh`, `nextpr.sh`, `fullreview.sh`) exited without a STOP: it was killed or crashed, and nothing says how far it got. Check `gh pr view N --json state,reviewDecision,mergeable` and the tail of `$STATE/queue.log`. Merged: restart with the steps after it. Closed: as `closed without merging`. Open: restart from N (`nextpr.sh` starts each PR from its state on GitHub). If the log shows it dying again at the same point, BLOCKED with that tail. |
| `could not read the reviews` or `could not read the review comments` | `queue.sh` saw a review land but could not read it (a GitHub request failed), so it neither merged nor stopped on a count it did not have. Check `gh auth status` and `gh api rate_limit`. If reads work again, restart from N. If they keep failing, BLOCKED with the error. |
| `could not count review rounds` | `nextpr.sh` could not read the reviews or comments `extras/rounds.sh` counts (a GitHub request failed), so it asked for nothing. Check `gh auth status` and `gh api rate_limit`. If `REPO=$REPO extras/rounds.sh N` works again, restart from N. If it keeps failing, BLOCKED with the error. |
| `nextpr.sh missing in <dir>` | `chain.sh` prints this when `nextpr.sh` is missing **or not executable**: the scripts were deleted or damaged under the queue. `<dir>` is normally `$RUN/extras`: check `test -x "$RUN/extras/nextpr.sh"`. If that fails (missing, or there without its execute bit), `$RUN` is the damaged copy, and the adapter would start a proposed restart with `$RUN/bin/mq`, which copies that same damaged directory: write no `restart.steps`. BLOCKED, with the steps left; options: (a) the person restores the skill and runs `mq start $PROFILE <steps>` from an intact installed copy themselves (`mq answer` would rerun this damaged copy); (b) they skip the queue for now. If `$RUN/extras/nextpr.sh` is there and executable (the message named another directory), restart from the first step that was left. |
| `checks.sh missing in <dir>` | As the `nextpr.sh missing` row above: the scripts were deleted or damaged under the queue. Check `test -r "$RUN/extras/checks.sh"`; missing, and `$RUN` is the damaged copy (BLOCKED, no `restart.steps`); there, restart from the first step that was left. |
| `round cap N reached, U findings unanswered` | Nothing was spent. Answer every open finding as the `FINAL` rows of **Round cap** say, then restart from N. |
| `could not list the open PRs` (`STOP list:`) | An `AUTO_REFILL=1` queue could not read the open PRs (`extras/listprs.py`: `gh pr list` failed), so it stopped instead of reporting done; no PR was touched. Check `gh auth status` and `gh pr list --repo $REPO`. Once they work, restart it the same way, with `AUTO_REFILL=1` and no steps; PRs it already merged are no longer open. If the list keeps failing, BLOCKED with the error. |
| `done` (`Merge queue: all done`) | See **Done** below. |
| `died` | See **Died** below. |
| anything else | BLOCKED, with the stop line quoted. |

### Reading the findings

GitHub returns 30 items a page, oldest first, so a read without `--paginate` on a PR with many reviews or comments misses the newest ones. Fetch every page into a file, then filter, as separate commands; never pipe the fetch into `jq`, because a failed or partial fetch then reads as "no finding":

```bash
gh api "repos/$REPO/pulls/N/comments" --paginate --jq '.[]' > "$STATE/comments-N.json"
```
```bash
gh api "repos/$REPO/pulls/N/reviews" --paginate --jq '.[]' > "$STATE/reviews-N.json"
```

CodeRabbit is the exact login `coderabbitai[bot]` in these REST lists (`coderabbitai` in `gh pr view --json`), never any login that merely contains it. The root inline comments: `jq -s '[.[]|select(.in_reply_to_id==null and .user.login=="coderabbitai[bot]")]' "$STATE/comments-N.json"`. The newest CodeRabbit review's body: `jq -rs '[.[]|select(.user.login=="coderabbitai[bot]")]|sort_by(.submitted_at)|last|.body // empty' "$STATE/reviews-N.json"`.

Use a result only when its fetch and its `jq` both exited `0`. A fetch that failed or printed an error, a `jq` that failed, or no CodeRabbit review where the stop line says there is one, leaves the findings **unknown**: retry once, then BLOCKED with the error. An unknown read is never "nothing left": it never justifies a reply that says all is fixed, a restart as fixed, or a resolve.

### Before a resolve

`@coderabbitai resolve` approves every open finding at once, fixed or not, so a row that says to resolve means: first prove nothing is left. The queue's own resolves (`queue.sh`, `fullreview.sh`) make the first check below themselves (`extras/unanswered.sh`) and stop instead of resolving.

1. **No unanswered root comment.** Fetch every page into a file first, then count, as two commands; never pipe the fetch into `jq`, because a failed or partial fetch then counts as `0`:

   ```bash
   gh api "repos/$REPO/pulls/N/comments" --paginate --jq '.[]' > "$STATE/comments-N.json"
   ```
   ```bash
   jq -s '
     ([.[]|select(.in_reply_to_id!=null and .user.login!="coderabbitai[bot]")|.in_reply_to_id]) as $answered
     | [.[]|select(.in_reply_to_id==null and .user.login=="coderabbitai[bot]")|select(.id as $i|$answered|index($i)|not)]|length' "$STATE/comments-N.json"
   ```

   Count only when the fetch exited `0`. A fetch that failed, or printed an error, leaves the count **unknown**, never `0`: retry it once, then BLOCKED with its error. The count must print `0`.
2. **Every answered root comment is really answered.** A reply only lowers the count. For each root comment that has one, read the reply: it must say "fixed in `<sha>`" (check that the fix is on the branch, against the code) or give the reason the finding does not apply. A reply that only promises a fix ("will fix", "good catch"), or a fix that is not on the branch, leaves the finding open.
3. **No open finding in the review body.** Read the newest CodeRabbit review's body over every page, as **Reading the findings** says: each finding there ("Outside diff range", nitpicks) must be fixed on the branch, which you check against the code, not against a reply. A read that failed, or that found no CodeRabbit review, is unknown: retry once, then BLOCKED, and no resolve.

Anything left by any of the three is a finding to handle (the `CHANGES_REQUESTED` row), not to resolve.

### Round cap (MAX_ROUNDS, default 10)

A PR that CodeRabbit keeps sending back converges slowly: each fix adds code and the next review finds the
neighbouring gap. A **round** is a CodeRabbit review that left at least one inline finding. The stop line carries
`round=N/10`, and `extras/rounds.sh PR` prints `rounds=N majors=M unanswered=U`. Most rounds are COMMENTED while the
decision stays CHANGES_REQUESTED, so the review state is no guide. `MAX_ROUNDS` (env) caps them:

- **Rounds 1 to 9:** fix **every valid finding**, whatever its severity and however deep the design edge: a Minor too,
  a heavier hardening too. Do not file an issue instead of fixing. An issue is only for a finding that belongs to a
  different feature or cannot be verified here.
- **Round 10 or more, no Major/Critical finding:** `STOP … FINAL majors=0`. Make **no code change**. File one GitHub
  issue per finding (public repo: no infrastructure references), reply to every root comment with its issue number,
  then restart. `nextpr.sh` sees the cap, spends no review, comments `@coderabbitai resolve`, waits for the checks and
  merges.
- **Round 10 or more, one or more Major/Critical:** `STOP … FINAL majors=M`. Fix **only** the Major/Critical findings
  (one push, tests first); file an issue per Minor/nit and reply to each with its number. Rounds go on until a review
  has no Major, at which point the bullet above applies.
- A restart at the cap with findings still unanswered stops with `round cap N reached, U findings unanswered` and
  spends no review.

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

The queue process is gone without recording an exit (killed, or crashed). Use only the **current** queue's progress: `mq status $PROFILE` prints `pending (this queue's log): …`, the steps of `$STATE/queue.steps` with no `merged N`, `retargeted N`, `already on <base>: N` or `closed N` line after the last `--- mq queue` marker in `queue.log`. A line before that marker is an earlier queue's and proves nothing about this one. Restart with the pending steps (write them to `$STATE/restart.steps`, step 6), after checking with `gh pr view` that the first one is not already merged (a merge can land without its log line; `nextpr.sh` skips a merged PR in any case). If the pending list is empty (the queue died after logging its last step), write no `restart.steps`: check with `gh pr view` that every step of `queue.steps` is merged, closed or on the base, and if so the queue's work is finished, so follow **Done**. If `queue.log` has no marker, or the pending list (empty or not) does not agree with what GitHub shows, BLOCKED.

## Fixer rules

These apply to every fix above.

**Do**
- Copy in the repo-local config the build needs that the worktree does not have: the profile's `COPY_FILES` are copied from `REPO_DIR` by the adapter; check they are present.
- Check the PR is a **draft** (`gh pr view N --json isDraft`). If not, `gh pr ready N --undo` **before** any push. A push to a ready PR spends a review.
- Check out the PR branch in `WORKTREE`. Verify each finding against the code before acting.
- Fix every valid finding in **one** push. Run the touched modules' tests first with the profile's `BUILD_CMD` (the profile's `BUILD_ALLOW` is what permits it). An empty `BUILD_CMD` means the profile names no test command: say so in the report instead of guessing one.
- Reply to every root inline comment only **after** the push has landed. A reply that names a commit not on GitHub misleads the reviewer.
- File an issue for anything valid but out of scope (`gh issue create`). Not as a way to avoid a valid fix: see **Round cap**.
- Do not wait for CI or a review after the push. Reply, write the report and restart; the queue's own check wait covers a run still pending, and a red one stops before a review is spent. Keep tool output small (`--log-failed | tail`, `grep`).
- If the profile sets `MIGRATION_DIR` and the PR adds a numbered migration whose number a merged or queued PR already takes on the base branch, renumber it to the next free number in the PR before any push, and say so in the reply. Do not renumber a migration that is already on the base branch.

**Ask, don't guess.** Return `needs-advice` **without pushing** when:
- you would dispute a CodeRabbit finding;
- the fix changes a design or a public API, or touches more than about three files beyond the ones the review named;
- a CI failure is still not understood after one read of the failing log;
- a merge conflict is outside docs, a changelog or the version catalog;
- anything touches security, migrations or user data.

Before you return `needs-advice` or write BLOCKED, leave `WORKTREE` clean: abort a merge, cherry-pick or rebase you started (`git merge --abort`, `git cherry-pick --abort`, `git rebase --abort`) and leave no uncommitted edit or new file, so the next run can check out a clean base. The adapter is only a safety net (the rows are in `docs/adr/0002`, "Worktree recovery"). In its own default worktree it saves what it finds under `$STATE/interrupted/` (diffs, the untracked files themselves), then aborts, resets and cleans. In a worktree named by `MQ_WORKTREE`/`WORKTREE`, leftover plain edits and new files block the next event with nothing saved or discarded; an unfinished merge, cherry-pick, revert or rebase there is **not** left alone: the adapter saves it, aborts it and resets the tracked files, and the next run goes on if that leaves the worktree clean. It blocks instead, changing nothing, when the operation holds an autostash, when a submodule has changes, when untracked files sit beside it in a worktree it does not own, or when what the abort would restore cannot be read; and a save or an abort that fails blocks the next event in any worktree, with nothing reset. A detached commit you made and did not push (a rebuild) is kept as `refs/mq/kept/<profile>/<time>` before the next checkout, but push it or say so in the report: a kept ref is a rescue, not a handoff.

Use `needs-user` only for something no run can decide for the person (a product choice, a credential, a decision to ship).

**Never**
- Start, stop or restart a queue yourself: `mq start` and `mq add` are the adapter's and the person's, never a run's. Restart only by proposing steps in `$STATE/restart.steps` (step 6), and only the steps a row tells you to restart with: from a PR you fixed, from N on a row with nothing to fix (`rate limited`, `no full review`), the steps after a step that turned out done, or the steps in the Died row (Done never restarts, and neither does an empty list of steps: that is Done);
- merge a PR other than the one in the event, except the bot PRs in Done;
- merge without a CodeRabbit approval and green required checks, or use `--admin`. The one exception is a bot PR in Done: CodeRabbit never reviews those, so green required checks are its whole gate;
- mark a PR ready (other than `gh pr ready N --undo`), or touch a PR outside the event. The exceptions are the bot PRs in Done and the queue preparation in **Before a restart**: drafting, retargeting and rebuilding the PRs you are about to restart the queue with, and nothing else on them;
- request a review (`@coderabbitai` in a comment) other than `@coderabbitai resolve` when a row says so;
- print, paste or commit secrets, tokens or local config.

## Model and strikes

The adapter chose your model before it started you. A **strike** is an earlier stop run on the same PR (its first attempts in `runs.log`); a stop that was BLOCKED without a run (`model=-`) is no strike and no last run. The first and second stops on a PR (strikes 0 and 1) run on Haiku, the third (strike 2) on Opus, and the fourth is BLOCKED without a run. A PR whose last run returned `needs-advice` on Haiku goes to Opus; on Opus, BLOCKED. Within one event, a `needs-advice` from Haiku is run again on Opus by the adapter, for every event type, so you do not restart the queue for that.

Each run is **fresh**: never resume an earlier run's context, and do not rely on the transcript. Everything a later run must know goes into `state.md`: design rulings ("option A: merged flag, sync version-gating tracked in a later PR") go under the PR's heading the moment you make them, so the next run does not undo them.

## Report

Append this to `state.md`, exactly this shape, and nothing else in the final message. A run that ends with neither this report, a `BLOCKED:` line nor a `STALE:` line is treated as failed and blocks the queue for a person.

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

Do not restart the queue. Do not leave a PR ready that the queue would not have marked ready. Exit. The adapter notifies the person: every notification is a line in `$STATE/notify.log`, and also a desktop notification where one exists (`osascript` on macOS, `notify-send` elsewhere). On a machine with neither, `notify.log` and `mq status` are the only channel, so whoever runs the queue there watches them. They answer with `mq answer $PROFILE "<answer>"`, which relaunches a run with `EVENT=answer`; on `answer`, read the BLOCKED entry and the answer, carry out the answer, then do the restart the original event called for.

## Before a restart

- Draft every queued PR that is not up next (`gh pr ready N --undo`), and check `gh pr list --json number,isDraft` afterwards. New PRs keep arriving as ready.
- Order: dependencies first (stacked or conflicting PRs after what they build on), then cheapest to review.
- A PR stacked on a branch that merged: retarget it (`gh pr edit M --base $BASE_BRANCH`), checking `baseRefName` first, since GitHub often retargets it a few seconds after the merge.
- A stacked PR whose base was **squash**-merged still carries the base's commits. Rebuild it: `git checkout --detach origin/$BASE_BRANCH`, cherry-pick only its own commits, `git push --force-with-lease=<branch>:<old sha> origin HEAD:refs/heads/<branch>` (a detached HEAD has no branch to push by default, so name the destination; `<old sha>` is the branch's head before the rebuild), and say so in a PR comment.
- PRs you or other agents open while a queue runs go up as **drafts** and never mention `@coderabbitai`; the queue marks each ready on its turn.
- Hold PRs that must not ship yet out of the list entirely (a migration a merge would auto-deploy).
