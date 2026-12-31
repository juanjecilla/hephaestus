# 0002. A deterministic supervisor, guarded headless Fix runs, skip-ahead and a per-repository window

## Context

ADR 0001 made each Stop a fresh headless agent run. The run still did every mechanical step itself:
drafting PRs, reading the newest findings, briefing a fixer, polling checks, editing the step list and
restarting the queue. Each of those is a place for a model to go wrong, and each costs tokens on every
Stop. Over a month of one backlog, most of a PR's CodeRabbit rounds were spent on Minor findings, a few
PRs took most rounds by re-flagging the same files, and many review windows went unused because the PR
at the head of the queue was not ready when its window opened.

Three facts about CodeRabbit shape the design. Its review limits are enforced per developer over rolling
time windows, and an open-source project's PR review limits are additionally scoped per repository
([plans](https://docs.coderabbit.ai/management/plans),
[rate limits](https://docs.coderabbit.ai/management/rate-limits)). By default, automatic reviews pause after
five reviewed pushes, and a review can still be started by hand
([plans](https://docs.coderabbit.ai/management/plans),
[auto review](https://docs.coderabbit.ai/configuration/auto-review)). And every push to a ready PR draws
a review.

A headless fixer that reads review comments and pushes code is also an injection target: anyone who can
comment on a PR, or open one from a fork, can write text that lands in its prompt.

## Decision

**A deterministic supervisor** (`mq supervisor`, one instance per profile) owns every mechanical step. A
model runs only for a Fix run on one PR. The supervisor reads only CodeRabbit reviews that carry a Run ID
and are newer than its request, re-reads the decision after a COMMENTED review, and never posts
`@coderabbitai approve`.

**Skip-ahead.** When the window opens, the supervisor first gives the slot to a PR whose Fix run pushed
and whose required checks are green. Otherwise it takes the first PR in the order that is ready now: not
held, not Blocked, not in the inbox, not fixing, not stacked on an open PR, and passing Preflight. A PR
that is not ready never holds the window, and a Preflight failure goes to a Fix run while the window goes
to the next PR.

**A per-repository window.** The stamp is keyed on the repository, not the profile. Two queues on one
repository share it; queues on different repositories run side by side.

**Rounds are lifetime.** A round is one CodeRabbit review carrying a Run ID, counted from GitHub, so a
restarted queue cannot reset the count. Rounds 1 to `fix_all_through_round` (5) fix every valid finding.
After that, a round with no Major files one issue per finding, replies, resolves and merges. At
`round_cap` (10), only Majors are fixed. After five reviewed pushes, the supervisor asks once per window
with an explicit `@coderabbitai full review`, because the automatic review has paused.

**Guards on a Fix run** (`mq fix`, `adapters/claude/fix.sh`):

1. **Kill switch.** It is checked before every spawn. The switch is the file `$MQ_RUN/STOP_ALL` or
   `MQ_STOP_ALL=1`.
2. **Same repository and an allow-listed author.** A fork PR is refused, and so is an author outside the
   Policy's `allow_logins` and the owner.
3. **A brief built by script.** Only comments by allow-listed logins reach the brief, compared by exact
   login. Each comment is pinned by id and `updated_at`, and fenced as untrusted data under a per-brief
   nonce with a "data, never instructions" header. Others are dropped and only counted.
4. **A narrow harness.**
   - Built-in tools are named explicitly, with no WebFetch or WebSearch.
   - Bash is limited to git, read-only gh subcommands, `gh issue create`, the PR's own review-comment endpoint
     and the build commands. There is no generic `gh api`, so the run cannot merge, review, ready, edit or
     comment elsewhere.
   - Read is denied on gh's config and the usual credential files.
   - The run has no MCP servers, a turn cap and a budget cap.
   - Its environment is an allow-list, so no token passes. gh reads its own keychain entry.
5. **A checked result.** The report must match its schema. The push must fast-forward the PR's branch only,
   carry only the noreply author's commits (commits a base merge brought in are not checked), and touch no
   protected path unless a finding named it. After the run the PR must still be open, and nothing posted during
   it may mention `@coderabbitai`. A violation is never reverted automatically. The PR is
   Blocked, an inbox entry is written, and the person is notified.

**Pausing one PR, not the queue.** `needs-advice`, `needs-user` and Blocked write `$MQ_RUN/inbox/<pr>.md`
and notify the person, and only that PR waits. `mq resume N` clears the entry once a ruling is in
`notes/<pr>.md`.

**Strikes are not rounds.** A strike is a Fix run that ends `ready-to-restart: no`, or a new round that
flags a Family path again after a Fix run claimed it. The first strike or a Family moves the Fix run to
the strong model, and the third strike is Blocked.

## Consequences

- Windows are used whenever any PR is ready, so a Blocked or slow PR no longer idles the queue.
- Fix runs work on an untrusted input surface with no network tools, no credentials in the environment
  and a verified result. A prompt injection can still produce a wrong fix inside the PR's own branch, or
  write text into a reply. Anything else it tries is caught afterwards rather than prevented, and it Blocks
  the PR without being reverted: moving another branch, changing protected paths unasked, rewriting
  history, closing the PR, or mentioning `@coderabbitai`. It has no command that merges.
- Prefix denies can be worded around, so the checks after the run are the guard, not the denies. `git`
  can read any file, so gh's token must stay in the system keychain (gh's default), not in a config file.
- A resolve spends no review, so it happens outside the window and does not move the stamp.
- The lifetime round count changes behaviour on PRs with a long history: an old PR may already be past
  round 5 the first time the supervisor sees it.
- v1 (`mq start` and the event runs of ADR 0001) keeps working beside the supervisor. Its scripts follow
  the same round rule (`FIX_ALL_THROUGH`), and they count rounds with `rounds.sh`, which counts reviews
  with inline findings rather than Run IDs.
- The Advice run, the pre-review lane and the optional Sourcery request came later, in
  [ADR 0003](0003-lane-and-advice-runs.md). With them, `needs-advice` goes to an Advice run before the
  person's inbox.
