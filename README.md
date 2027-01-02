# hephaestus

Skills and tools to build with AI agents. Three modules so far:

- **Android accessibility**: audit an app, fix what you find, test it so it stays fixed, and hear what a screen reader hears.
- **UI design**: audit Web, Android, and iOS interfaces against a source-backed UI catalog, fix safe issues, and propose risky removals.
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

### UI design

| Skill | Does | Needs |
|---|---|---|
| [`ui-design`](skills/ui-design) | audits Web, Android, and iOS UI against a source-backed catalog of 68 rules; fixes safe issues and proposes risky removals; supports `--report-only`, `--platform web\|android\|ios`, `--scope <path\|screen>`, and `--deep` | python3; optional browser for runtime web measurements (Chrome/Playwright/DevTools); for Android audits, the companion `a11y-audit` (with `talkback-speak`, `device-toggles` and `contrast-check`) |

The canonical knowledge lives inside the skill: [catalog](skills/ui-design/references/catalog.md), [rules](skills/ui-design/references/rules.md), [source register and maps](skills/ui-design/references/sources.md), [profile notes](skills/ui-design/references/profile-tips.md), and platform layers for [Web](skills/ui-design/references/web.md), [Android](skills/ui-design/references/android.md), and [iOS](skills/ui-design/references/ios.md). The static scanners (`scan_web.py`, `scan_compose_ui.py`, `scan_swiftui.py`) are advisory by default and support `--json`, `--only`, and `--strict`. `audit_browser.js` returns advisory browser measurements; `validate_kb.py` checks catalog traceability.

### Agent workflow

| Skill | Does | Needs |
|---|---|---|
| [`coderabbit-merge-queue`](skills/coderabbit-merge-queue) | background queue: one PR per CodeRabbit review window, merges only on approval + green required checks. On each stop or finish an agent run reads [`RUNBOOK.md`](skills/coderabbit-merge-queue/RUNBOOK.md), fixes what it can, proposes a restart (which the adapter starts once the run succeeded) or asks you. Runs headless on Claude Code through an adapter; the runbook is portable | bash, gh, jq, and for the agent runs `claude` |

[`references/lessons.md`](skills/coderabbit-merge-queue/references/lessons.md) lists the incidents behind each script rule. [`docs/adr/0001-event-driven-queue-runs.md`](docs/adr/0001-event-driven-queue-runs.md) records why the agent runs per event instead of living in one session.

### Merge queue: usage

```bash
# once: a profile for your repo (see skills/coderabbit-merge-queue/profiles/example.env)
mkdir -p ~/.config/mq/profiles && cp skills/coderabbit-merge-queue/profiles/example.env ~/.config/mq/profiles/myrepo.env
# then edit it: REPO (owner/name), BASE_BRANCH, REPO_DIR (your checkout), BUILD_ALLOW and BUILD_CMD.
# The copy still says REPO=owner/repo; a queue started from it would run against that.
${EDITOR:-vi} ~/.config/mq/profiles/myrepo.env

skills/coderabbit-merge-queue/bin/mq start myrepo 620 624 base:648 593   # start the queue
skills/coderabbit-merge-queue/bin/mq add myrepo 640                     # add PRs to a running queue
skills/coderabbit-merge-queue/bin/mq status myrepo                      # verdict and the end of state.md
skills/coderabbit-merge-queue/bin/mq answer myrepo "option a"           # answer a BLOCKED question
```

State is in `~/.local/state/mq/<profile>/` (`state.md`, `runs.log`, `notify.log`, the queue's exit record); frozen copies of the scripts run from `~/.cache/merge-queue-run/`. Agent runs need Claude Code 2.1.314 or later. Notifications go to `notify.log` and, where it exists, `osascript` (macOS) or `notify-send`.

Also: [`snippets/AGENTS-agent-workflow.md`](snippets/AGENTS-agent-workflow.md) (git, review, bot-PR and release-train rules for agents, to paste into your `AGENTS.md`), [`snippets/AGENTS-a11y.md`](snippets/AGENTS-a11y.md) (rules to paste into your `AGENTS.md`) and [`snippets/gemini-prompts.md`](snippets/gemini-prompts.md) (the same workflow for Gemini in Android Studio).

## Install

Claude Code:
```
/plugin marketplace add juanjecilla/hephaestus
/plugin install hephaestus@hephaestus
```
*Checked 2026-11-21: both lines installed v0.1.0 from the public repo (`claude plugin marketplace add`, then `claude plugin install hephaestus@hephaestus`); `claude plugin validate .` passes. This tree declares v0.2.0 with the UI design module added.*

Other agents: copy `skills/<name>` into the folder your agent reads (`.agents/skills/`, `~/.claude/skills/`…). Each skill is self-contained except `a11y-audit`, which also calls `talkback-speak`, `device-toggles` and `contrast-check`, and `ui-design`, whose Android reference links to `a11y-audit`. Copy `a11y-audit` with those three too if you want `ui-design` to cover Android. Keep `a11y-audit` next to `ui-design` if you also want to run `ui-design`'s tests: `validate_kb.py` checks that link, so a copy without it fails validation.

The commands in `a11y-audit`'s `SKILL.md` (and in "Try it" below) are written from the root of this repo, as `skills/<name>/scripts/...`. In a copied installation, replace `skills/` with the folder you copied into, because the companions are siblings there too. From the project root of a `.agents/skills/` copy, `ui-design`'s Android checks run as:
```bash
python3 .agents/skills/a11y-audit/scripts/scan_compose.py <android-path>     # static scan
.agents/skills/a11y-audit/scripts/dump_tree.sh out search                     # dynamic scan of one screen
python3 .agents/skills/a11y-audit/scripts/tree_audit.py out/search.xml --density $(cat out/search.density)
python3 .agents/skills/talkback-speak/scripts/speak.py out/search.xml
```
For any install location, the same scripts are `<skill-dir>/../a11y-audit/scripts/...` and `<skill-dir>/../talkback-speak/scripts/...`, where `<skill-dir>` is the `ui-design` folder.

Test the UI design skill after changing it: `python3 skills/ui-design/extras/test/run_tests.py` from a checkout of this repo, or `python3 .agents/skills/ui-design/extras/test/run_tests.py` from the project root of a copied installation (use the folder you copied into, such as `~/.claude/skills/ui-design/extras/test/run_tests.py`). It needs the `a11y-audit` folder beside `ui-design`, as above. It uses headless Chrome when available for `audit_browser.js` and skips that test if Chrome is missing.

Test the merge queue scripts after changing them: `skills/coderabbit-merge-queue/extras/test/queue-test.sh` (needs jq; it runs the scripts against a fake `gh` and a fake `claude`).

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

The `ui-design` checkers are heuristics too. Static scanners use text patterns; `audit_browser.js` reads computed styles and geometry, not intent. They find candidates, not verdicts, and cannot judge copy quality, hierarchy, or whether an exception is deliberate. The skill verifies findings in context and still requires agent review of states, accessibility, and platform fit.

## Roadmap

More agent-workflow tooling (a release-notes generator from conventional commits, Dependabot regeneration workflows). Next in a11y: a `webview-audit`, Switch Access and Voice Access recipes, and Gemini in Android Studio prompt packs per skill.

## License

Apache-2.0.
