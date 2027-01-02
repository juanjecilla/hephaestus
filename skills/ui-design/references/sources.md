# Sources and traceability

Last checked: **2026-12-29**. This register records where the knowledge in this skill came from, what was inspected, and the coverage limits. Canonical links are to x.com; mirrors and APIs were used only to read public content.

No video files, screenshots, or extracted frames are stored in this repository.

## Source register

| ID | Source | What was used | License / use |
| --- | --- | --- | --- |
| S1 | gkurt, [How to unslop your UI — part 1](https://x.com/gkurttech/status/2136014514784989589) (2026-12-24) | Local frame-by-frame review of the 63 s video; 10 tips. | Paraphrased and mapped; link, do not copy the video. |
| S2 | gkurt, [part 2](https://x.com/gkurttech/status/2136422260567314558) (2026-12-25) | Local frame-by-frame review of the 60 s video; 10 tips. | Same. |
| S3 | gkurt, [part 3](https://x.com/gkurttech/status/2137095387035128179) (2026-12-27) | Local frame-by-frame review of the 61 s video; 10 tips. | Same. |
| S4 | gkurt, [part 4](https://x.com/gkurttech/status/2137453999968153607) (2026-12-28) | Local frame-by-frame review of the 60 s video; 10 tips. | Same. |
| S5 | gkurt, [part 5](https://x.com/gkurttech/status/2137800281685471526) (2026-12-29) | Local frame-by-frame review of the 64 s video; 10 tips. | Same. |
| S6 | gwevans, [deslop-ui tweet](https://x.com/gwevans6/status/2135441238375489556) (2026-12-22) and [skills repo](https://github.com/gwevans/skills) | The tweet lists the rules he featured; the skill file at pinned commit [`2eed0ee`](https://github.com/gwevans/skills/commit/2eed0ee47cc1e4589e5b97510f3ddd85b7001b61) has the full 53-bullet checklist, including the table and alignment rules added in PR #4. | MIT. Summarized; do not copy the skill file wholesale. |
| S7 | gkurt, [resource roundup](https://x.com/gkurttech/status/2137800282390036811) (2026-12-29) | Identified eight linked UI resources. | Link and metadata only. |
| S8 | gkurt, [public profile](https://x.com/gkurttech), read via public mirror tabs on 2026-12-29 | 239 original timeline posts (May 2024–Dec 2026), plus `with_replies` (477 captured entries), `media`, and `sort=popular` tabs. Useful extra guidance is listed in [profile-tips.md](profile-tips.md). | Link and paraphrase. Mirror is not exhaustive; see coverage note below. |
| S9 | gkurt, profile UI guidance and tools (subset of S8) | Dated pointers `P01`–`P16` in [profile-tips.md](profile-tips.md), used as rule sources. | Link and paraphrase. |
| S10 | Linked and related resources (R1–R12 below) | Metadata, approaches, and only the parts relevant to this catalog. | Per-resource license noted below. |

### Video media verified

| Video | Media ID (for re-checking) | Local file | Duration |
| --- | --- | --- | --- |
| S1 | `2135982446243876864` | `p1.mp4` | 63.0 s |
| S2 | `2136420224379367424` | `p2.mp4` | 60.0 s |
| S3 | `2136991361878446080` | `p3.mp4` | 60.6 s |
| S4 | `2137358724113002496` | `p4.mp4` | 60.0 s |
| S5 | `2137745661437022208` | `p5.mp4` | 63.6 s |

The videos were downloaded temporarily from the public X media endpoints and sampled into contact sheets. Each tip was read from frames and checked against the spoken/caption text where present. Re-download instructions are intentionally omitted because media URLs expire; use the canonical post and media ID.

### Linked resources (S10)

| ID | Resource | Metadata and focus | License / note |
| --- | --- | --- | --- |
| R1 | [impeccable.style](https://impeccable.style) | By Paul Bakaus (@pbakaus). Agent workflow to remove slop, improve existing UI, create new UI, and check it. | Site checked 2026-12-29. Commercial/product terms are on the site; link only. |
| R2 | [heydamir/unslop](https://github.com/heydamir/unslop) | Claude skill that turns vibecoded, AI-looking UI into a designed interface. Commit [`86c7e48`](https://github.com/heydamir/unslop/commit/86c7e48a902b3ebab404a79489efdf16ae068773). | **CC-BY-4.0**; attribution required. |
| R3 | [usehallmark.com](https://usehallmark.com) | "Design taste for coding agents." Deals one of 50 themes, uses real photographs, and checks its own work. | Site checked 2026-12-29; link only. |
| R4 | [unslop-anything.dev](https://unslop-anything.dev) | Free skill that reviews screens, scores them out of 24, and fixes what makes an app look AI-generated. | Site checked 2026-12-29; link only. |
| R5 | [una/unslop-ui](https://github.com/una/unslop-ui) | A skill with 50 checks for finding and fixing what makes an interface look AI-generated; explicitly derived from gkurt's video series. Commit [`c8b18b5`](https://github.com/una/unslop-ui/commit/c8b18b584a1af490132067fb710a87f09b183c40). | MIT. Reference for comparison and coverage; not copied. |
| R6 | [felipebasurto/unslop-ui](https://github.com/felipebasurto/unslop-ui) | Agent skill focused on copy, charts, and dashboards: eyebrows, numbering, botsplaining, decorative icons, badges, and status dots; uses opt-in surface rules. Commit [`073666a`](https://github.com/felipebasurto/unslop-ui/commit/073666a5afcfdf64d9ad890cbc4ed2d7681a3594). | MIT. Reference for comparison. |
| R7 | [febbhav/signs-of-ai-design](https://github.com/febbhav/signs-of-ai-design) | Field guide to the visual tells of AI-generated design, modeled on "Signs of AI writing"; can be used as a rules file. Commit [`854b46f`](https://github.com/febbhav/signs-of-ai-design/commit/854b46f18dee5cc174d45cec8cd4f3142fe46984). | CC BY-SA 4.0 per the repository license file; GitHub's license detector reports `NOASSERTION`. Do not copy text without checking share-alike terms. |
| R8 | [vocab.design](https://vocab.design) | gkurt's visual dictionary of UI/design terms with live demos, aliases, and relationships. | Site checked 2026-12-29; link only. |
| R9 | [gkurt/floating-ellipsis](https://github.com/gkurt/floating-ellipsis) | Package for detecting and customizing text truncation/ellipsis. | MIT per repository metadata checked 2026-12-29. |
| R10 | gkurt's CSS and tooling posts in [profile-tips.md](profile-tips.md) | Includes `sibling-index()`, `linear()`, `text-wrap`, `scrollbar-gutter`, `interpolate-size`, and layout tooling such as `yoga-prove`. | Link and paraphrase. |
| R11 | [Game UI Database](https://www.gameuidatabase.com) | Reference library for game interface patterns; recommended in a gkurt reply about adapting principles across games. | Site; link only. |
| R12 | [Nielsen Norman Group: Inverted Pyramid](https://www.nngroup.com/articles/inverted-pyramid/) | Linked by gkurt to explain putting the strongest, most important point first; he notes it applies to UI too. | Link and paraphrase. |

## Primary standards used

Only standards needed to clarify platform guidance and deterministic checks are referenced.

| Area | Standard / documentation | Used for |
| --- | --- | --- |
| Web accessibility | [WCAG 2.2](https://www.w3.org/TR/WCAG22/) | Accessible names, focus visibility, target size, contrast, motion preferences, not stripping labels/keyboard behavior during cleanup. |
| Web performance | [web.dev: Cumulative Layout Shift](https://web.dev/articles/cls) | Reserving space for media and dynamic states (`layout-10`). |
| Web state | [MDN: URLSearchParams](https://developer.mozilla.org/en-US/docs/Web/API/URLSearchParams), [History API](https://developer.mozilla.org/en-US/docs/Web/API/History_API) | Keeping filters and tabs in the URL (`behavior-08`). |
| Web scrolling | [MDN: overscroll-behavior](https://developer.mozilla.org/en-US/docs/Web/CSS/overscroll-behavior) | Containing inner-list scroll chaining (`behavior-09`). |
| Android design | [Material 3](https://m3.material.io/), [Compose Material 3](https://developer.android.com/develop/ui/compose/designsystems/material3) | Native component roles, color roles, typography, state layers. |
| Android accessibility | [Compose accessibility](https://developer.android.com/develop/ui/compose/accessibility) and the companion `a11y-audit` skill | Native labels, semantics, touch targets, state descriptions. |
| iOS design | [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) | Native navigation, controls, typography, touch targets, platform expectations. |
| iOS implementation | [SwiftUI documentation](https://developer.apple.com/documentation/swiftui), [SF Symbols](https://developer.apple.com/sf-symbols/) | Native state, animation, and symbol usage. |

## Coverage notes and gaps

- **Videos:** all 50 tips (5 parts × 10) were watched frame-by-frame. The exact wording in the videos can change with platform translations; this catalog paraphrases the instruction and records the tip number.
- **gwevans:** the skill changed during research (PR #4 added table/alignment rules). The mapping below is pinned to `2eed0ee`; the tweet is cited separately for provenance. The skill explicitly says project design rules outrank it.
- **Profile mirror:** the public mirror returned 239 original posts and 477 entries on `with_replies`; X search is login-gated and the mirror may omit replies, deleted posts, or threads. The profile tabs `media` and `popular` were also checked for additional examples. Dates are the mirror's display dates. Treat counts as "captured at check time", not a complete archive.
- **Linked resources:** metadata and scope were verified from repositories/sites. They evolve; the catalog records the date and pinned commit rather than vendoring their contents.
- **Primary standards:** cited where needed for platform constraints, not as a substitute for platform documentation.
- **Deliberately out of scope:** copied videos/frames, generated rule datasets, a browser automation dependency, device farms, and an exhaustive catalog of every external design skill.

## Rule source maps

The canonical rule definitions are in [rules.md](rules.md). A source can map to more than one canonical rule, and several tips can map to one rule.

### gkurt videos → canonical rules

Code format: `S<part>-P<part>-<tip>`.

| Source | Video tip (summarized) | Canonical rule |
| --- | --- | --- |
| S1-P1-01 | No colored left borders | visual-01 |
| S1-P1-02 | Delete extra text | copy-01 |
| S1-P1-03 | Never nest modals | behavior-01 |
| S1-P1-04 | Write like a person, not a brochure | copy-03 |
| S1-P1-05 | Critique it, then delete more | process-02, copy-01 |
| S1-P1-06 | Badges are for exceptions | hierarchy-01 |
| S1-P1-07 | No layout shift | layout-10 |
| S1-P1-08 | Make the full row clickable | behavior-02 |
| S1-P1-09 | Study real apps | process-01 |
| S1-P1-10 | Use one skeleton | behavior-05 |
| S2-P2-01 | No glows or gradients | visual-02 |
| S2-P2-02 | Emoji are not icons | visual-04 |
| S2-P2-03 | No fake live dots | visual-03 |
| S2-P2-04 | No eyebrow labels | copy-07 |
| S2-P2-05 | Fix your scrollbar | behavior-09 |
| S2-P2-06 | Buttons name the action | copy-05 |
| S2-P2-07 | Use fewer font sizes | visual-14 |
| S2-P2-08 | Avoid unusual characters | copy-08 |
| S2-P2-09 | Don't invent numbers | copy-11 |
| S2-P2-10 | Reuse components | consistency-02 |
| S3-P3-01 | Don't draw your photos | visual-15 |
| S3-P3-02 | Never use the sparkles icon | visual-05 |
| S3-P3-03 | Write dates and numbers one way | copy-10 |
| S3-P3-04 | Use color only for meaning | visual-07 |
| S3-P3-05 | Highlight rows on hover | behavior-03 |
| S3-P3-06 | One primary button | hierarchy-02 |
| S3-P3-07 | Delete AI words | copy-12 |
| S3-P3-08 | Use fewer borders | visual-09 |
| S3-P3-09 | Keep every page the same width | layout-05 |
| S3-P3-10 | Align everything exactly | layout-07 |
| S4-P4-01 | Make it feel like one app | consistency-01 |
| S4-P4-02 | No toast for the obvious | behavior-06 |
| S4-P4-03 | Say what went wrong | copy-13 |
| S4-P4-04 | Line up your numbers | layout-12 |
| S4-P4-05 | No arrows on buttons | hierarchy-03 |
| S4-P4-06 | Use words customers know | copy-04 |
| S4-P4-07 | No grid backgrounds | visual-11 |
| S4-P4-08 | Stop fading everything in | behavior-07 |
| S4-P4-09 | Number only real steps | copy-09 |
| S4-P4-10 | Match nested corners | layout-13 |
| S5-P5-01 | One strong visual anchor | hierarchy-04 |
| S5-P5-02 | Beige is the new AI slop | visual-12 |
| S5-P5-03 | Keep filters in the URL | behavior-08 |
| S5-P5-04 | No separator characters | copy-08 |
| S5-P5-05 | Don't squeeze text | layout-11 |
| S5-P5-06 | Put controls next to what they change | layout-02 |
| S5-P5-07 | Skip the greeting | copy-14 |
| S5-P5-08 | Group related things | layout-01 |
| S5-P5-09 | Change the default font and icons | visual-13 |
| S5-P5-10 | Show logos, skip the names | consistency-03 |

### gwevans `deslop-ui` → canonical rules

Pinned to commit `2eed0ee`. The 53 bullets are numbered in file order across sections: Text, Less UI, Layout, Behavior, Consistency, Process.

| Source | Bullet (summarized) | Canonical rule |
| --- | --- | --- |
| GW-01 | Delete text the user doesn't need to act; no over-explaining sublabels | copy-01 |
| GW-02 | Words customers understand; one term per concept; no codebase jargon | copy-04 |
| GW-03 | Secondary explanations in tooltips, not sublabels/walls of text | copy-06 |
| GW-04 | Show each fact once per page | copy-02 |
| GW-05 | HTML inputs need one label; sublabel only for an error | copy-06 |
| GW-06 | Plain, literal copy; no slogans, cute headings, or "X, not Y" | copy-03 |
| GW-07 | Buttons name the exact action | copy-05 |
| GW-08 | No eyebrow labels, zero-padded numbering, or all caps | copy-07, copy-09 |
| GW-09 | Never join words with separator characters | copy-08 |
| GW-10 | No decorative or unusual characters | copy-08 |
| GW-11 | Never invent placeholder metrics or stats | copy-11 |
| GW-12 | Be as minimal as reasonably possible | copy-01 |
| GW-13 | Delete low-value data unless actionable | copy-01 |
| GW-14 | Fewest borders possible; never nest | visual-09 |
| GW-15 | Don't repeat a bordered input in every table row | visual-10 |
| GW-16 | Never use a colored left border as an accent | visual-01 |
| GW-17 | Badges only for exceptions | hierarchy-01 |
| GW-18 | Color only for meaning; hierarchy with type size/weight first | visual-07, visual-14 |
| GW-19 | Keep routine destructive actions neutral until confirmation | visual-08 |
| GW-20 | No glows, gradients, pulsing dots, or decorative icons | visual-02, visual-03, visual-06 |
| GW-21 | Never use sparkle icons | visual-05 |
| GW-22 | Emoji are not icons; use a proper icon set | visual-04 |
| GW-23 | Hide a section when it does not apply | behavior-10 |
| GW-24 | Empty state says what the user gets; CTA only when they can add data | behavior-10 |
| GW-25 | Upsell/cross-sell may show before the user can act | behavior-10 |
| GW-26 | Use proximity to group related items | layout-01 |
| GW-27 | Put each control next to the thing it changes | layout-02 |
| GW-28 | Main content above the fold on a 14-inch laptop; check narrow widths | layout-03 |
| GW-29 | One dominant element | hierarchy-04 |
| GW-30 | Shared page container; use available width before truncating; no extra max widths | layout-04, layout-11 |
| GW-31 | Put padding on the parent, not every child | layout-06 |
| GW-32 | One alignment per section | layout-07 |
| GW-33 | Align edges exactly; sibling controls same size | layout-07 |
| GW-34 | Stacked blocks share edges; forms align with their table | layout-08 |
| GW-35 | Size table columns to content; leftover width to one column | layout-09 |
| GW-36 | Never wrap names, dates, amounts, or statuses in table cells | layout-09 |
| GW-37 | Style or hide default OS scrollbars on inner lists | behavior-09 |
| GW-38 | No layout shift; reserve loading/hover/selected space; no selection weight change | layout-10 |
| GW-39 | Full row clickable with a cue before hover | behavior-02 |
| GW-40 | Summary first; cap long lists with Show more | behavior-04 |
| GW-41 | One skeleton matching the final layout; no chained skeletons or empty flash | behavior-05 |
| GW-42 | One filled primary button per view | hierarchy-02 |
| GW-43 | Never nest modals | behavior-01 |
| GW-44 | Tabs and filters in the URL | behavior-08 |
| GW-45 | Reuse existing components; apply changes to sibling pages | consistency-02 |
| GW-46 | Simple not bland; one strong visual anchor | hierarchy-04 |
| GW-47 | Logos instead of words for recognizable brands | consistency-03 |
| GW-48 | Monospace only for literal machine text; body font in menus | consistency-04 |
| GW-49 | Charts: straight lines, square marks, show isolated points | consistency-05 |
| GW-50 | Large redesign: ~3 structurally different sketches, then wait | process-03 |
| GW-51 | Use helpful design MCPs/product research tools | process-01, process-04 |
| GW-52 | Critique the screen, then delete more | process-02 |
| GW-53 | Clean obsolete plumbing and zombie code | process-05 |
