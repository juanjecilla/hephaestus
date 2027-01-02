---
name: ui-design
description: Audit and clean up the visual and interaction quality of web, Android, and iOS interfaces using a source-backed UI rule catalog. Use when building, reviewing, restyling, or cleaning up any UI (pages, components, forms, tables, charts, dashboards, mobile screens) or when asked to "deslop", remove AI-looking design, review UI copy/layout, or apply the How to unslop your UI rules. Audits, fixes safe issues, and proposes risky removals.
license: Apache-2.0
---

# ui-design

A runnable design-quality audit for **Web, Android, and iOS**. It combines a generic core of 68 topic-first rules with platform layers, deterministic candidate scanners, browser measurements, and agent judgment. The knowledge is local and traceable: see [references/catalog.md](references/catalog.md), [references/rules.md](references/rules.md), [references/sources.md](references/sources.md), and [references/profile-tips.md](references/profile-tips.md).

## Options

Parse these from the request. Defaults: **audit, fix safe issues, propose risky removals**.

| Flag | Behavior |
| --- | --- |
| `--report-only` | Audit and report only. Do not edit files, run formatters/codemods, or apply fixes. |
| `--platform web\|android\|ios` | Choose the platform layer. If omitted, detect from the scoped files/project (`.html/.css/.js/.ts/.jsx/.tsx/.vue/.svelte` → web; Compose `.kt` → android; `.swift`/Xcode → ios). If mixed and ambiguous, ask once. |
| `--scope <path\|screen>` | A file/directory path, or a screen/route/component name. If a screen name is given, locate its files and state that list before editing. If no scope is given, use the files the user is discussing, or ask in a repo with mixed areas. |
| `--deep` | Longer audit: scan the full scope (not only changed files), read all relevant references, inspect all states (loading, empty, error, disabled, selected, hover/focus, long content, narrow widths), compare sibling pages, check multiple viewports, and validate candidates thoroughly. Still fix only safe issues by default and propose risky ones. |

Rules can also be narrowed in conversation (e.g. "only copy and layout"). Never treat the flags as permission to delete features or facts.

## Workflow

### 1. Establish context and precedence

1. Read the project's own instructions/design system and the user's explicit request first. **Project/user rules and requested styling win** over this skill. Follow `process-06`: rules serve intent, not blind compliance.
2. Identify the platform, scope, and available run/build/browser tools. Do not install dependencies or restructure the project just to run a check.
3. Read [references/rules.md](references/rules.md) and the platform layer:
   - [references/web.md](references/web.md)
   - [references/android.md](references/android.md)
   - [references/ios.md](references/ios.md)
   For `--deep`, also read [references/catalog.md](references/catalog.md), [references/profile-tips.md](references/profile-tips.md), and the relevant parts of [references/sources.md](references/sources.md).
4. Note explicit exceptions before flagging: native system fonts/icons (Android/iOS), a real color key, brand-mandated styling, data visualizations, and anything the user asked to keep. On Android, consult the companion `a11y-audit` skill for accessibility specifics rather than duplicating or weakening them. It is the sibling folder `<skill-dir>/../a11y-audit/`: read its `SKILL.md`, and run its static scanner with `python3 <skill-dir>/../a11y-audit/scripts/scan_compose.py <android-path>` (Python 3 only; its device checks also need `adb` and a connected device). Its full audit also calls three more sibling skills, so whenever you copy this skill, copy all four folders next to it, keeping the layout: `<skill-dir>/../a11y-audit/`, `<skill-dir>/../talkback-speak/`, `<skill-dir>/../device-toggles/` and `<skill-dir>/../contrast-check/`. Its commands are written `skills/<name>/scripts/...`: there `skills/` stands for `<skill-dir>/..`, the folder that holds this skill, so replace that prefix with `<skill-dir>/..` when you run them (running them as written from that folder's parent works only when the folder is named `skills`). If a folder is missing, say which of its checks were not run (the detailed semantics checks, the spoken output, the font-scale and density passes, or contrast) instead of guessing at them. On iOS, use HIG/Xcode accessibility inspection (`a11y-audit` is Android/Compose-focused).

### 2. Run deterministic candidates first

Scripts are **advisory by default** and are meant to be called by this skill before judgment. They find candidates, not verdicts. Use `--json` for structured output and `--only <rule[,rule]>` to focus. `--strict` makes a scanner exit 1 when candidates remain after filtering; use it in CI only after triage, never as a claim that the UI is good. Scripts exit 0 normally.

`<skill-dir>` is the folder this skill is installed in. `<web-path>`, `<android-path>` and `<ios-path>` are paths in the project being audited:

```bash
# Web static candidates
python3 <skill-dir>/scripts/scan_web.py --json <web-path>

# Android Compose static candidates
python3 <skill-dir>/scripts/scan_compose_ui.py --json <android-path>

# iOS SwiftUI static candidates
python3 <skill-dir>/scripts/scan_swiftui.py --json <ios-path>

# Optional web runtime measurements on a rendered page
# (paste <skill-dir>/scripts/audit_browser.js in DevTools or inject it with the browser tool, then:)
#   window.__uiAudit()
#   await window.__uiAudit.watchLayoutShift(1500)
```

`window.__uiAudit()` audits the whole document and lists at most 30 findings per rule, in document order. When `summary.rulesWithMoreCandidates` is not empty, the listing for those rules is incomplete, and a candidate in the requested component can be among the unlisted ones. Do not report the component clean for those rules: inspect its elements directly (for example `getComputedStyle` on the component and its children for gradients and shadows), or re-run the audit on a page, story or route that renders only that component, and say which of the two you did.

Platform filters:

| Platform | Static scanner | Runtime / render support |
| --- | --- | --- |
| Web | `scan_web.py` | `audit_browser.js` on a rendered page when a browser/dev server is available; otherwise state that runtime layout was not measured. |
| Android | `scan_compose_ui.py` | Use existing build/emulator/screenshot tools if available; otherwise static + code review. |
| iOS | `scan_swiftui.py` | Use existing Xcode/simulator/screenshot tools if available; otherwise static + code review. |

Catalog, rules, and profile notes are read-only context. Do not add generated reports to the repo unless the user asks.

### 3. Verify every candidate and inspect what scripts cannot see

1. Open the cited file/line and read enough surrounding code to understand intent. Open the rendered page/screen when available, at desktop and narrow widths (`--deep`: include 320–360 px/mobile, tablet, and desktop or the platform equivalents, plus long content and states).
2. **Confirm, mark exception, or dismiss** each candidate. Candidate scanners cannot detect brand intent, polite exceptions, data-bearing gradients, hover-only native differences, or whether copy sounds human. A clean scan is not a pass.
3. Do the agent-only review from the canonical rules: copy quality and repetition, hierarchy/anchor, visual noise, spacing/proximity, platform fit, interaction states, loading/empty/error/disabled, keyboard/focus/touch, responsive behavior, consistency across sibling pages, and whether any existing accessibility or feature behavior would be lost.
4. For `--deep`, inspect related sibling components/pages and cross-cutting patterns (repeat the same issue across the feature), verify source-backed rules that apply, and check any runtime layout-shift/overflow/alignment facts reported by `audit_browser.js`. `audit_browser.js` caps listed findings at 30 per rule: `summary.total` and `summary.byRule` count every candidate, `summary.displayed` is the number listed, and `summary.rulesWithMoreCandidates` names the capped rules.

### 4. Classify and apply changes

**Default mode (no `--report-only`): fix safe issues now, propose risky removals.**

**Safe fixes** are local and preserve facts, features, accessible names, keyboard behavior, and requested styling:

- remove decorative copy/wrappers/labels that do not carry facts or actions; de-duplicate a repeated label/helper line;
- rename a vague button ("Submit"/"OK") to the exact action only when its accessible name already contains the new visible label (WCAG 2.5.3 Label in Name: a speech-input user can say what they see). `<button aria-label="Submit invoice">Submit</button>` renamed to "Send invoice" is a proposal, not a safe fix, because "Send invoice" is not in the name. Any rename that changes the accessible name is a proposal unless the user approves it;
- replace a sparkle/emoji decorative icon with a semantic icon or text, preserving accessible labels;
- remove purely decorative glows/gradients/grid backgrounds when they are not brand-requested/data-bearing;
- fix spacing, alignment, shared container width, parent padding, table column sizing/nowrap, numeric alignment + tabular numerals, nested radii, and media dimensions/aspect-ratio;
- reduce unnecessary borders, disable a redundant toast for already-visible success only when an equivalent accessible success announcement (a live region or status message) remains, never by removing a live region, give a matching single skeleton, reserve layout space, contain inner overscroll, style scrollbars safely;
- remove tiny tracked uppercase eyebrows/separator characters/decorative numbering when the text remains intact;
- normalize obvious date/number/unit formatting to one existing project format; add a visible focus style if missing; add URL state for tabs/filters when the routing pattern already exists;
- update sibling instances of a component/layout when the change is the same local fix, all uses are verified, and each instance is inside the requested scope (`--scope`, or the files the user named). List instances outside that scope as proposals with their locations; apply them only with the user's approval.

**Risky or intent-changing actions: do not apply silently; propose them.** Examples:

- deleting sections, pages, data fields, columns, filters, features, routes, or whole tables; hiding information because it might be noise;
- redesigning navigation, hierarchy, information architecture, or a whole flow; replacing a modal flow or changing destructive confirmations;
- replacing real photos/illustrations/brand assets; changing a user-requested theme/brand/font/color; switching design systems;
- preserving a pattern that might be an intentional exception or doing anything where product meaning is unclear;
- changing API contracts, deleting state/plumbing used by another client, or broad refactors; removing or rewriting accessibility semantics, labels, keyboard handlers, or focus management.

For each proposed change, give the file/screen location, why, the exact diff direction, and the safest alternative. If the user explicitly approves in the same request, apply it; otherwise leave it as a proposal. Never remove facts, features, accessible names, keyboard behavior, or requested styling to make a screenshot cleaner. Never invent photos/stats or run destructive commands without consent.

If `--report-only`: make no edits and present the same confirmed/dismissed/proposed breakdown.

### 5. Verify and report

1. Re-run the relevant scanner(s) on the scope. Confirm intended candidates changed; explain accepted exceptions. If runtime tools are available, re-check affected screens/states and accessibility behavior. Run the project's existing tests/build when feasible; do not invent a test pass.
2. Check the diff for accidental deletions of labels, semantics, keyboard/focus behavior, URLs, responsive behavior, or requested styling. Mention files changed and files intentionally untouched.
3. Report in this shape:

```md
## UI audit — <platform> · <scope>
Mode: default fixes | --report-only | --deep

### Confirmed and fixed
- `<rule-id>` `<path:line or screen>` — evidence → safe fix applied.

### Confirmed, proposed (needs intent/approval)
- `<rule-id>` `<location>` — evidence → recommended change + risk/alternative.

### Dismissed candidates / exceptions
- `<rule-id>` `<location>` — why it is deliberate or false positive.

### Checks run
- `scan_*` command + summary; browser/runtime or build/test commands if run.
- What was not checked (e.g. no rendered browser/device, no real screen reader).

### Residual risks
- Short, specific list; never claim a clean pass from scripts alone.
```

Reference rule IDs in findings so findings trace back to [references/rules.md](references/rules.md) and [references/sources.md](references/sources.md). Keep fixes small and reviewable; do not copy video/frame assets or vendor external skill text.

## Quick guardrails

- Generic core lives in `references/rules.md`; platform mechanics live in `web.md`/`android.md`/`ios.md`. Do not apply web-only mechanics (URL filters, hover-only cues, custom scrollbars) as blanket native rules.
- Native system fonts (Roboto/SF Pro) and platform icon sets (Material Symbols/SF Symbols) are valid; generic font/icon rules target unconsidered template defaults.
- Scripts stay advisory; `--strict` is only a CI gate after triage. A no-candidate run never proves good design.
- The source register is pinned and dated. If a rule seems to conflict with the project, follow the project and record the exception.
