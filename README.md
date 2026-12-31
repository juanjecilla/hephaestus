# hephaestus

Skills and tools to build with AI agents. Two modules so far:

- **Android accessibility**: audit an app, fix what you find, test it so it stays fixed, and hear what a screen reader hears.
- **Agent workflow**: merge a backlog of agent-written PRs behind a rate-limited AI reviewer, one at a time, and stop the moment something needs judgement.

> Hephaestus, the Greek god of the forge, was lame, and built his own assistive technology: golden maidens who helped him walk (Iliad 18). Build what you need.

Built for the talk *a11y on Android? AI makes it easy* (DevFest Jerez 2026). Works with Claude Code, and with any agent that reads `SKILL.md` files.

## Skills

### Android accessibility

| Skill | Does | Needs |
|---|---|---|
| [`a11y-audit`](skills/a11y-audit) | static scan of Compose sources + tree audit of a running screen, report per person | python3, adb |
| [`a11y-pr-review`](skills/a11y-pr-review) | accessibility review of a diff, scanner on added lines only, usable in CI | git, python3 |
| [`content-description-gen`](skills/content-description-gen) | proposes localised descriptions for static images, for review | a vision-capable model |
| [`a11y-fix`](skills/a11y-fix) | idiomatic fixes + tests (semantics assertions, ATF) | your code |
| [`device-toggles`](skills/device-toggles) | TalkBack, font scale, display size, animations, contrast, colour filters, screenshots, recordings, reset | adb |
| [`talkback-speak`](skills/talkback-speak) | approximates what TalkBack says, as text | python3 |
| [`contrast-check`](skills/contrast-check) | WCAG contrast of a pair, of Material colour schemes, of hard-coded colours | python3 |

### Agent workflow

| Skill | Does | Needs |
|---|---|---|
| [`coderabbit-merge-queue`](skills/coderabbit-merge-queue) | the router: which subskill to load for each step, the install line, the Rules. The scripts live in its `bin/`; the reference is [`RUNBOOK.md`](skills/coderabbit-merge-queue/RUNBOOK.md) | bash, gh, jq |
| [`merge-queue-run`](skills/merge-queue-run) | start, add to, check, restart and resume a queue: one PR per CodeRabbit review window, merged only on approval + green required checks | bash, gh, jq |
| [`merge-queue-fix`](skills/merge-queue-fix) | fix a PR a queue stopped on: the Fix-run protocol, round rules, Family and strikes, the read-only Advice run, the two fixer agents | bash, gh, jq; `claude` for headless runs |
| [`merge-queue-preflight`](skills/merge-queue-preflight) | the gate before a review is requested, the repository's Policy, and the pre-review lane | bash, gh, jq, python3 |
| [`merge-queue-bots`](skills/merge-queue-bots) | a daily sweep that merges dependency-bot PRs one at a time when their checks are green and they are approved; launchd template included | bash, gh, jq |
| [`coderabbit-pre-review`](skills/coderabbit-pre-review) | deterministic checks over a branch's diff for the findings that send PRs back for another round (git paths without `-z`, unpaginated reads, swallowed failures, locale and store-listing parity, migration numbers, test names, docs and PR-text drift), plus a checklist for the judgement calls. The queue's Preflight runs it | git, python3, jq |

[`references/lessons.md`](skills/coderabbit-merge-queue/references/lessons.md) lists the incidents behind each script rule. [`docs/adr/0001-event-driven-queue-runs.md`](docs/adr/0001-event-driven-queue-runs.md) records why the agent runs per event instead of living in one session; [`docs/adr/0002-supervisor-headless-guards.md`](docs/adr/0002-supervisor-headless-guards.md) records the supervisor, the guards on its headless Fix runs, skip-ahead and the per-repository window; [`docs/adr/0003-lane-and-advice-runs.md`](docs/adr/0003-lane-and-advice-runs.md) the pre-review lane and the Advice run; [`docs/adr/0004-subskill-split-and-bot-sweep.md`](docs/adr/0004-subskill-split-and-bot-sweep.md) the split into subskills and the bot sweep.

### Merge queue: usage

```bash
# once: a profile for your repo (see skills/coderabbit-merge-queue/profiles/example.env)
mkdir -p ~/.config/mq/profiles && cp skills/coderabbit-merge-queue/profiles/example.env ~/.config/mq/profiles/myrepo.env

skills/coderabbit-merge-queue/bin/mq start myrepo 620 624 base:648 593   # start the queue
skills/coderabbit-merge-queue/bin/mq add myrepo 640                     # add PRs to a running queue
skills/coderabbit-merge-queue/bin/mq status myrepo                      # verdict and the end of state.md
skills/coderabbit-merge-queue/bin/mq answer myrepo "option a"           # answer a BLOCKED question

# or the supervisor: no agent between stops, guarded Fix runs, an inbox per PR (RUNBOOK.md "Supervisor")
skills/coderabbit-merge-queue/bin/mq supervisor myrepo 620 624 593      # run as a tracked background command
MQ_PROFILE=myrepo skills/coderabbit-merge-queue/bin/mq resume 624       # after writing the ruling in notes/624.md
MQ_PROFILE=myrepo skills/coderabbit-merge-queue/bin/mq stop-all         # the kill switch

# dependency-bot PRs: one sweep (run it daily; launchd template in coderabbit-merge-queue/launchd/)
skills/coderabbit-merge-queue/bin/mq bots -p myrepo
```

State is in `~/.local/state/mq/<profile>/` (`state.md`, `runs.log`, the queue's exit record); frozen copies of the scripts run from `~/.cache/merge-queue-run/`.

Also: [`snippets/AGENTS-agent-workflow.md`](snippets/AGENTS-agent-workflow.md) (git, review, bot-PR and release-train rules for agents, to paste into your `AGENTS.md`), [`snippets/AGENTS-a11y.md`](snippets/AGENTS-a11y.md) (rules to paste into your `AGENTS.md`) and [`snippets/gemini-prompts.md`](snippets/gemini-prompts.md) (the same workflow for Gemini in Android Studio).

## Install

Claude Code:
```
/plugin marketplace add juanjecilla/hephaestus
/plugin install hephaestus@hephaestus
```
*Checked 2026-11-21: both lines install v0.1.0 from the public repo (`claude plugin marketplace add`, then `claude plugin install hephaestus@hephaestus`); `claude plugin validate .` passes.*

Other agents: copy `skills/<name>` into the folder your agent reads (`.agents/skills/`, `~/.claude/skills/`…). Each skill is self-contained except `a11y-audit`, which also calls `talkback-speak`. The merge-queue family is one unit: `coderabbit-merge-queue` (the router and its `bin/`), its four subskills (`merge-queue-run`, `merge-queue-fix`, `merge-queue-preflight`, `merge-queue-bots`) and `coderabbit-pre-review`. They reference each other by sibling path, so copy all six together, or run the installer, which links them into `~/.claude/skills` and the fixer agents into `~/.claude/agents`:

```bash
skills/coderabbit-merge-queue/bin/mq-install            # dry run: prints what it would do
skills/coderabbit-merge-queue/bin/mq-install --apply    # links them; --copy copies; --force moves an existing entry aside
```

Test the merge queue scripts after changing them: `skills/coderabbit-merge-queue/extras/test/queue-test.sh` (needs jq, git and python3; it runs the scripts against a fake `gh` and a fake `claude`, and runs the Policy, Preflight, supervisor, lane, bot-sweep, installer and pre-review suites too).

## Try it in two minutes

```bash
adb devices                                         # an emulator or test device, not someone's phone
skills/a11y-audit/scripts/dump_tree.sh out home
python3 skills/a11y-audit/scripts/tree_audit.py out/home.xml --density $(cat out/home.density)
python3 skills/talkback-speak/scripts/speak.py out/home.xml
python3 skills/a11y-audit/scripts/scan_compose.py path/to/your/ui/module
```
Then ask your agent: *"Use the a11y-audit skill on this app, then a11y-fix on the errors."*

## Honest limits

The scripts are heuristics. They find missing labels, small targets, gesture-only controls and bad text sizes. They cannot judge whether a label is **good**, whether the reading order makes sense, or whether a person can finish a task. A clean run is not a pass: test with TalkBack and with people who use it.

## Roadmap

More agent-workflow tooling (a release-notes generator from conventional commits, Dependabot regeneration workflows). Next in a11y: a `webview-audit`, Switch Access and Voice Access recipes, and Gemini in Android Studio prompt packs per skill.

## License

Apache-2.0.
