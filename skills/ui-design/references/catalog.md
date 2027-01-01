# UI design knowledge catalog

This is the map of what the `ui-design` skill knows: the canonical sources, the reusable rules, platform guidance, and the checks that can be automated. The knowledge lives in this repository so the skill is usable offline; external links are for provenance and re-checking.

## Knowledge layout

| File | Role |
| --- | --- |
| [../SKILL.md](../SKILL.md) | Runnable workflow, flags, safety rules, and output format. |
| [rules.md](rules.md) | Canonical topic-first rules (`copy-*`, `visual-*`, `hierarchy-*`, `layout-*`, `behavior-*`, `consistency-*`, `process-*`) with exceptions and check type. |
| [sources.md](sources.md) | Source register, pinned commits, coverage limits, and full source→rule maps for the 50 video tips and 53 gwevans bullets. |
| [profile-tips.md](profile-tips.md) | Extra principles, CSS technique series, and tools found while scouting the profile. |
| [web.md](web.md) | Web platform translation: semantic HTML, CSS, accessibility, URL state, browser checks. |
| [android.md](android.md) | Compose/Material 3 translation and native exceptions, with a link to the companion `a11y-audit` skill. |
| [ios.md](ios.md) | SwiftUI / Human Interface Guidelines translation and native exceptions. |

## Source snapshot (checked 2026-12-29)

### 1. gkurt — "How to unslop your UI" (parts 1–5)

Five one-minute videos posted 2026-12-24 through 2026-12-29, 10 tips each = **50 tips**, all reviewed frame-by-frame from downloaded copies. They are the backbone of the visual and interaction rules, with useful nuance added in replies:

- The tips are strongest in parts 1–3, but parts 3–5 still matter even though they are less flashy ([P05](profile-tips.md#principles-and-design-advice)).
- Rules are not blind bans. A left border on table rows is fine; the tell is the colored left accent on cards or rounded elements ([P02](profile-tips.md#principles-and-design-advice)).
- The aim is intentional UI. If a pattern is really wanted, use it deliberately, not on autopilot ([P01](profile-tips.md#principles-and-design-advice)).

Topic coverage: copy and labels, color/glow noise, icons and sparkle tells, modals and full-row interaction, layout shift, skeletons, width and alignment, URLs for filters, scrollbars, component reuse, hierarchy, numbers, nested radii, empty states, and research/iteration.

### 2. gwevans — `deslop-ui`

A 53-bullet checklist shared in a 2026-12-22 tweet and maintained in [`gwevans/skills`](https://github.com/gwevans/skills) (MIT, pinned at `2eed0ee`, which includes the table/alignment additions from PR #4). It overlaps gkurt's videos and adds precise layout, table, chart, empty-state, and process rules:

- text minimalism, one label per control, exact-action buttons, no invented metrics;
- fewer borders, no bordered inputs in every table cell, neutral destructive actions;
- shared containers, parent padding, exact alignment, table column rules, no cell wrapping;
- summary-first lists, Show more, one skeleton, URL-backed filters;
- chart defaults, monospace scope, logos vs. names;
- three structurally different redesign sketches before coding, design MCP research, cleanup of obsolete plumbing.

The source maps in [sources.md](sources.md) normalize all 53 bullets into the canonical rules. Where gwevans and gkurt overlap, the rule has both citations; where gwevans is stricter on tables/layout, the canonical rule includes the newer wording.

### 3. gkurt profile and related work

Public profile scouting (239 original posts, plus a 477-entry capture from `with_replies`, media, and popular tabs) found:

- **Principles:** rules are not blind; iterate; maximalist UI still needs good copy; sparkle icon history; inverted-pyramid scanning; Game UI Database; placeholder examples confuse users; generated colors need review.
- **CSS craft series (25 tips):** `text-wrap: balance/pretty`, `:nth-child(... of ...)`, `sibling-index()`, `linear()`, `oklch`/`color-mix()`/relative color, `contrast-color()`, `accent-color`, `scrollbar-color`, `scrollbar-gutter`, scroll snapping, scroll-driven animations, `overscroll-behavior`, and `border-image`. See [profile-tips.md](profile-tips.md).
- **Tools:** [vocab.design](https://vocab.design), [floating-ellipsis](https://github.com/gkurt/floating-ellipsis), [yoga-prove](https://github.com/gkurt/yoga-prove), [deictic](https://github.com/gkurt/deictic).

### 4. Thread resources (eight links from the roundup tweet)

| Resource | What it contributes | License / status | How this catalog uses it |
| --- | --- | --- | --- |
| [`gwevans/skills`](https://github.com/gwevans/skills) | 53-rule `deslop-ui` checklist | MIT, pinned `2eed0ee` | Primary overlay; mapped bullet-by-bullet. |
| [impeccable.style](https://impeccable.style) | Agent workflow to remove slop, improve, create, and check UI | Site/product; checked 2026-12-29 | Referenced for its workflow framing; not copied. |
| [`heydamir/unslop`](https://github.com/heydamir/unslop) | Claude skill to turn vibecoded UI into a designed interface | CC-BY-4.0, pinned `86c7e48` | Related practice; attribution noted, no text copied. |
| [usehallmark.com](https://usehallmark.com) | 50 themes, real photographs, self-checking design skill | Site; checked 2026-12-29 | Informs the "real photos" and theme-choice emphasis. |
| [unslop-anything.dev](https://unslop-anything.dev) | Screen review, /24 scoring, fixes | Site; checked 2026-12-29 | Reference for scoring/review framing. |
| [`una/unslop-ui`](https://github.com/una/unslop-ui) | 50 checks explicitly derived from gkurt's series | MIT, pinned `c8b18b5` | Compared for coverage; not copied. |
| [`felipebasurto/unslop-ui`](https://github.com/felipebasurto/unslop-ui) | Copy, charts, dashboard tells with opt-in surface rules | MIT, pinned `073666a` | Reinforces copy/chart/dashboard checks and opt-in surface handling. |
| [`febbhav/signs-of-ai-design`](https://github.com/febbhav/signs-of-ai-design) | Field guide to visual tells of AI design | CC BY-SA 4.0 per license file (GitHub detector: unknown), pinned `854b46f` | Inspiration for the audit vocabulary; no text copied. |

### 5. Primary standards

Used only where they settle a platform constraint: [WCAG 2.2](https://www.w3.org/TR/WCAG22/), [web.dev CLS](https://web.dev/articles/cls), [MDN URLSearchParams](https://developer.mozilla.org/en-US/docs/Web/API/URLSearchParams), [MDN Overscroll behavior](https://developer.mozilla.org/en-US/docs/Web/CSS/overscroll-behavior), [Material 3](https://m3.material.io/), [Android Compose accessibility](https://developer.android.com/develop/ui/compose/accessibility), [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/), [SwiftUI](https://developer.apple.com/documentation/swiftui), and [SF Symbols](https://developer.apple.com/sf-symbols/).

## Canonical topic map

There are **68 canonical rules** after deduplication. Every source tip maps into one or more of them; no source is left as an ungrouped bullet.

### Copy and content (14)

- `copy-01` Delete text not needed to act · `copy-02` Say each fact once · `copy-03` Plain literal copy · `copy-04` User's words, one term · `copy-05` Exact-action button labels
- `copy-06` One label per control; tooltip for secondary help · `copy-07` No eyebrow/zero-pad/all-caps labels · `copy-08` No separator characters · `copy-09` Number only real steps
- `copy-10` One format for dates/numbers/units · `copy-11` No invented stats · `copy-12` No hype/AI filler · `copy-13` Name the error and recovery · `copy-14` Skip greetings/decorative intros

### Visual noise, color, and depth (15)

- `visual-01` No colored left-border accents · `visual-02` No decorative glows/gradients · `visual-03` No fake pulsing live dots · `visual-04` No emoji icons; one icon set
- `visual-05` No sparkle icons · `visual-06` No decorative icons · `visual-07` Color only for meaning; type for hierarchy · `visual-08` Neutral routine destructive actions
- `visual-09` Fewest borders, never nested · `visual-10` No bordered input in every table row · `visual-11` No grid backgrounds · `visual-12` Avoid beige/serif/terracotta template look
- `visual-13` Choose font/icons intentionally (native system defaults are fine) · `visual-14` Short type scale · `visual-15` Real photos, not drawn stand-ins

### Hierarchy and components (4)

- `hierarchy-01` Badges only for exceptions · `hierarchy-02` One filled primary per view · `hierarchy-03` No arrows on buttons · `hierarchy-04` One strong visual anchor

### Layout and geometry (13)

- `layout-01` Proximity · `layout-02` Controls next to what they change · `layout-03` Main content above fold; narrow widths · `layout-04` Shared container and available width
- `layout-05` Same page width · `layout-06` Padding on parent · `layout-07` Exact alignment; sibling control sizing · `layout-08` Shared column edges/form-to-table alignment
- `layout-09` Table columns sized to content; no cell wrapping · `layout-10` Reserve loading/hover/selected space; no shift · `layout-11` Do not squeeze text · `layout-12` Numeric alignment + tabular numerals · `layout-13` Nested radius matches parent minus gap

### Interaction and states (10)

- `behavior-01` Never nest modals · `behavior-02` Full-row clickable with pre-hover cue · `behavior-03` Row hover reinforcement · `behavior-04` Summary first + Show more
- `behavior-05` One matching skeleton, no chaining/flash · `behavior-06` No toast for obvious success · `behavior-07` Motion with a budget · `behavior-08` Tabs/filters in URL
- `behavior-09` Inner scrollbars and overscroll contained · `behavior-10` Hide non-applicable sections; honest empty states

### Consistency and platform fit (5)

- `consistency-01` One-app visual consistency · `consistency-02` Reuse components across sibling pages · `consistency-03` Logos for known brands, with accessible names
- `consistency-04` Monospace only for literal machine text · `consistency-05` Plain charts: straight lines, square marks, isolated points

### Process and research (7)

- `process-01` Study real products · `process-02` Critique, then delete more · `process-03` Three structurally different redesign sketches first
- `process-04` Use design MCP/research tools when available · `process-05` Remove obsolete plumbing · `process-06` Rules serve intent; project/user rules win
- `process-07` Name UI concepts precisely

## What is deterministic and what stays judgment

| Check type | Rules covered | Scripts |
| --- | --- | --- |
| Static web candidates | Colored left borders, gradients, pulse/fade patterns, sparkles, grid backgrounds, hidden scrollbars, eyebrow labels, separator copy, vague button/error/stat/hype/greeting copy | `scripts/scan_web.py` |
| Static Compose candidates | Sparkles/AutoAwesome, gradients, infinite transitions, vague buttons, separator/stat/error/hype/greeting copy, obvious `Toast` | `scripts/scan_compose_ui.py` |
| Static SwiftUI candidates | Sparkle SF Symbols, gradient types, colored shadows, pulse/repeat animation, vague buttons, separator/stat/error/hype/greeting copy | `scripts/scan_swiftui.py` |
| Browser measurements | Computed left borders, gradients/glows, pulse animations, grid backgrounds, nested borders/radii, font-size inventory, default-font+lucide combination, warm-beige template signature, vague/vague-arrow buttons, emoji controls, sparkle icon references, separator/zero-padded numbering/hype/greeting/error/stat copy, primary-button count, row hit coverage, numeric-cell alignment and wrapping, alignment outliers, squeezed/overflowing text, unsized media, finite entrance-animation count, hidden scrollbars | `scripts/audit_browser.js` |
| Agent checks | Everything marked `agent`: semantics, copy quality, states, hierarchy, proportions, interaction behavior, design-system fit, platform conventions, before/after screenshots | Skill workflow |

Candidates are never proof. A finding can have a deliberate exception, and a clean script run does not mean a screen is good. Run scripts only as a floor. The skill docs explain each exception and the remediation workflow.

## Known limits

- Pixel geometry can be measured, but "is this the right anchor?" and "does this copy sound human?" cannot. Those stay with the agent's visual and code review.
- Static scanning is text-based: it will miss generated class names, CSS-in-JS values, and logic hidden in helpers. Browser measurement requires a rendered page and cannot see every state without the agent navigating them.
- Native scanners cover Compose/SwiftUI source patterns only; they do not render the app and do not replace accessibility/platform review.
- The profile mirror is not a complete archive, and external resources change. Re-check pinned links and dates when updating the catalog.
