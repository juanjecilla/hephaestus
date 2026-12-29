# UI rules

The canonical, topic-first rules for `ui-design`. They synthesize the video series, gwevans' `deslop-ui`, the linked resources, profile tips, and platform guidance. The source map in [sources.md](sources.md) traces every input rule to these IDs.

## How to read a rule

- **Tell**: a visible pattern that makes an interface feel unconsidered or generated.
- **Candidate**: a finding from a deterministic script. It still needs visual or code verification.
- **Confirmed finding**: a candidate or manual observation checked against the screen, states, and project rules.
- **Safe fix**: a local change that removes noise or inconsistency without deleting facts, features, accessible names, keyboard behavior, or an explicit user choice.
- **Platform layer**: the Web, Android, or iOS translation in [web.md](web.md), [android.md](android.md), or [ios.md](ios.md).

**Precedence:** explicit user choices and the project's design system win. Platform conventions win where a generic rule fights them (system fonts and system icon sets are normal on native platforms). Skip a rule when the exception applies, and say so in the report. Rules are for intentional design, not blind bans.

The **Check** column names deterministic helpers. Everything else is an agent check. Scripts only report candidates; see each script's docstring for its exact pattern and false-positive limits.

## Copy and content

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| copy-01 | Delete text the user does not need in order to act. Remove helper lines, repeated labels, low-value counts, timestamps, KPI tiles, and share bars unless someone can act on them. | Keep prices, limits, deadlines, consequences, legal/safety information, and format hints people genuinely get wrong. | S1-P1-02, S1-P1-05, GW-01, GW-12, GW-13, S9-P01 | agent |
| copy-02 | Say each fact once. Do not repeat a heading as a subtitle or a label as a helper line. | Legal or safety repetition may be required; a receipt or summary may need to repeat a value out of context. | GW-03, GW-04, GW-05 | agent |
| copy-03 | Write plain, literal copy. Name the thing or action; no slogans, cute headings, or "X, not Y" phrasing. | Marketing headlines are allowed to sell, but still write them plainly. | S1-P1-04, GW-06 | agent |
| copy-04 | Use the user's words, with one term per concept across every surface. Do not leak codebase names, device IDs, or internal jargon unless the audience is expert users who use those terms. | Domain terms the audience genuinely uses. | S4-P4-06, GW-02 | agent |
| copy-05 | Button labels name the exact action ("Create invoice", "Send invite", not "Submit", "OK", or "Confirm"). | Cancel, Close, and Back already say what they do. | S2-P2-06, GW-07 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| copy-06 | One label per control. Put helpful secondary explanation in a tooltip, not a permanent sublabel; reserve a sublabel for an error. | Persistent help when people routinely get the input wrong, or when a tooltip would hide required information. | GW-03, GW-05 | agent |
| copy-07 | Drop eyebrow labels, zero-padded numbering, and all-caps labels that only decorate a heading. | Real abbreviations, labels users speak (e.g. "VAT"), and branded wordmarks. | S2-P2-04, GW-08 | script: scan_web, audit_browser; agent |
| copy-08 | Do not join words with separator characters (`word · word`, or a vertical bar between words) or decorative glyphs (`¶`, `§`); use layout to separate the items. | A range dash, minus sign, or code sample where the character is literal. | S2-P2-08, S5-P5-04, GW-09, GW-10 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| copy-09 | Number only real steps or ranked order; otherwise use unnumbered layout. | Actual multi-step flows or ordered lists. | S4-P4-09, GW-08 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser; agent |
| copy-10 | Write dates, numbers, money, and units one way everywhere. Pick a locale-aware format and keep decimals consistent. | A quotation or external source that must keep its original wording. | S3-P3-03 | agent |
| copy-11 | Show only real, measured numbers and claims. Never invent placeholder metrics such as "10,000+ happy customers" or "7x faster"; show actual content or the product. | None. If a number is illustrative, label it as an example. | S2-P2-09, GW-11 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| copy-12 | Delete hype and AI filler: seamless, supercharge, elevate, effortless, cutting-edge, unleash, transformative, and similar words. Say what the product does and stop. | A quoted brand voice that deliberately uses one of these words. | S3-P3-07, S9-P03 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| copy-13 | Say what went wrong and how to fix it. Replace "Oops! Something went wrong" with the cause and a recovery action; if the cause is unknown, say what is safe. | Never hide the only safe recovery path. | S4-P4-03 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| copy-14 | Skip greetings and decorative intros; start with the content under a heading that says what is there. | Onboarding or conversational products where a greeting is part of the product. | S5-P5-07 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |

## Visual noise, color, and depth

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| visual-01 | Remove colored left-border accents on cards and rounded rows. Separate with space, a quiet fill, or a real key. | Real color keys (calendar categories, chart series), table row rules, and plain separators that are not decorative accents. | S1-P1-01, GW-16, S9-P02 | script: scan_web, audit_browser; agent |
| visual-02 | Remove decorative glows, gradients, and colored shadows from cards, text, and buttons; use a flat color. | A gradient that carries information (chart scale, mask hinting at overflow). Brand-mandated decoration needs a deliberate exception. | S2-P2-01, GW-20 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| visual-03 | Remove pulsing dots and pulsing indicators unless they represent a real live state. | A real live update, recording, or streaming indicator. | S2-P2-03, GW-20 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| visual-04 | Do not use emoji as UI or navigation icons. Use one consistent icon set with matching weight and size. | Emoji typed by the user as content, or a product whose language deliberately uses them. | S2-P2-02, GW-22 | script: audit_browser; agent |
| visual-05 | Never use sparkle icons for AI or magic actions. Pick an icon that matches the meaning, or name the action in words. | None as a default; sparkle-free semantic icons are fine. | S3-P3-02, GW-21, S9-P04 | script: scan_web, scan_compose_ui, scan_swiftui, audit_browser |
| visual-06 | Remove decorative icons. Every icon carries information or is an action. | A brand mark or an empty-state illustration that genuinely helps comprehension. | GW-20 | agent |
| visual-07 | Use color only for meaning (selected, warning, error, category). Build hierarchy with type size and weight first. | The color itself is the data, or the brand's own color system. | S3-P3-04, GW-18 | agent |
| visual-08 | Keep routine destructive actions neutral until the confirmation step; do not paint a column of red "Remove" links. | Truly destructive or irreversible actions at the point of confirmation. | GW-19 | agent |
| visual-09 | Use the fewest borders possible and never nest them. Group with space and headings. | Dense tables and input grids where rules aid scanning; keep the rules quiet. | S3-P3-08, GW-14 | script: audit_browser; agent |
| visual-10 | Do not repeat a bordered input in every table row. Show the value as text with a caret and reveal the border on hover/focus. | Always-editable grids where the input affordance must stay visible. | GW-15 | script: audit_browser; agent |
| visual-11 | Remove grid lines and dot patterns behind pages or heroes. | A drawing canvas, chart, map, or other tool where the grid is functional. | S4-P4-07 | script: scan_web, audit_browser; agent |
| visual-12 | Avoid the default cream/beige page, italic serif heading, and terracotta button unless that is genuinely the brand. Take colors and type from the subject. | The brand's actual palette and type. | S5-P5-02 | script: audit_browser; agent |
| visual-13 | Change default generator fonts and icons where they are an unconsidered default. Choose type and icon weight that suit the subject. | Native apps should normally keep the platform system font and icon conventions. | S5-P5-09 | script: audit_browser; agent |
| visual-14 | Use a short type scale: a few sizes with weight and color doing the rest. | Data-dense or editorial screens with a deliberate scale; still keep it systematic. | S2-P2-07, GW-18 | script: audit_browser; agent |
| visual-15 | Use real photos. Do not draw or generate stand-ins where a real product, place, or person belongs; offer to add one or show a plain placeholder instead. | Illustration is legitimate when the product's visual language is illustrative and not pretending to be a photo. | S3-P3-01 | agent |

## Hierarchy and components

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| hierarchy-01 | Use a badge only for an exception someone must notice. Write normal states as plain text or metadata. | A status people scan for all day may need consistent tagging, but keep it quiet. | S1-P1-06, GW-17 | agent |
| hierarchy-02 | Use one filled primary button per view. Make other actions quiet. | Distinct steps in separate views; a genuinely repeated primary in a list needs a deliberate reason. | S3-P3-06, GW-42 | script: audit_browser; agent |
| hierarchy-03 | Remove arrows from button labels. Keep a chevron for a row that opens and an outbound arrow on a link that leaves the app. | Directional meaning is essential to the action, such as Back/Forward. | S4-P4-05 | script: audit_browser; agent |
| hierarchy-04 | Give each view one strong visual anchor made from real content: a photo, map, chart, or the number people came for. | Lists, settings, and forms scan better without a decorative hero. | S5-P5-01, GW-29, GW-46 | agent |

## Layout and geometry

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| layout-01 | Use proximity: related items sit close; larger gaps separate groups and create visual breaks. | Dense data tables where cell padding must stay uniform. | S5-P5-08, GW-26 | agent |
| layout-02 | Put each control next to the thing it changes instead of collecting unrelated controls in a "Quick actions" area. | Bulk actions for multiple selected items, or page-level controls. | S5-P5-06, GW-27 | agent |
| layout-03 | Keep the main content above the fold on a 14-inch laptop and check narrow widths. | Long forms and feeds naturally continue below the fold; keep the next action visible. | GW-28 | agent |
| layout-04 | Use the shared page container. Use the available width before wrapping or truncating; do not add extra text max-widths. Short forms and standalone cards may cap their width. | Editorial reading columns where line length needs a cap; document the choice. | GW-30 | agent |
| layout-05 | Keep every page and tab at the same content width and side margins. | Full-bleed media or canvas pages that intentionally break the container. | S3-P3-09 | agent |
| layout-06 | Put padding on the parent instead of repeating it on every child. | Children that must bleed to the parent edge. | GW-31 | agent |
| layout-07 | Pick one alignment per section. Align edges exactly and give sibling controls the same size. | Optically adjusted icons or intentional asymmetry. | S3-P3-10, GW-32, GW-33 | script: audit_browser; agent |
| layout-08 | Stacked blocks share column edges; a form above a table lines its fields up with the table columns. | Independent cards in a dashboard grid. | GW-34 | agent |
| layout-09 | Size table columns to their content and give leftover width to one column. Never wrap a name, date, amount, or status inside a cell. | Long prose cells may wrap. | GW-35, GW-36 | script: audit_browser; agent |
| layout-10 | Reserve space for loading, hover, and selected states. Give media dimensions and never change font weight on selection. No layout shift. | Intentional progressive disclosure that does not move the control being used. | S1-P1-07, GW-38 | script: audit_browser; agent |
| layout-11 | Do not squeeze text to fit a narrow box; use available width before wrapping, truncating, or shrinking. | Genuine fixed-width controls and table columns; check the narrowest supported width. | S5-P5-05, GW-30 | script: audit_browser; agent |
| layout-12 | Right-align numeric columns, keep consistent decimals, and use tabular numerals so decimal points line up. | Identifiers and phone numbers are text, not quantities. | S4-P4-04 | script: audit_browser; agent |
| layout-13 | Match nested corner radii: inner radius = outer radius minus the gap. | When the gap is wider than the outer radius, use one small radius. | S4-P4-10 | script: audit_browser; agent |

## Interaction and states

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| behavior-01 | Never nest modals. Find another mechanism, or make the second step inline. | A destructive confirmation on top of a dialog, if unavoidable; propose an alternative first. | S1-P1-03, GW-43 | agent |
| behavior-02 | Make the full row clickable, with one real link/action and a cue visible before hover. Keep focus visible and preserve text selection where needed. | Rows with multiple independent actions; keep separate hit areas. | S1-P1-08, GW-39 | script: audit_browser; agent |
| behavior-03 | Highlight rows on hover as reinforcement of the row affordance. | Touch-only surfaces where there is no hover. | S3-P3-05 | agent |
| behavior-04 | Show a summary first and cap long lists with "Show more". | Lists that must be complete for a task, such as an order review before payment. | GW-40 | agent |
| behavior-05 | Use one skeleton that matches the final layout. Never chain skeletons or flash an empty state while loading. | Very fast operations where no loading indicator is needed. | S1-P1-10, GW-41 | agent |
| behavior-06 | Do not show a toast for an obvious success. Show state in place; reserve transient feedback for something the user would otherwise miss. | Undo, background completion, or an action whose result is off-screen. | S4-P4-02 | script: scan_compose_ui; agent |
| behavior-07 | Stop fading everything in. Use motion with a purpose and a budget; animate state changes, not arrival of every block. | Purposeful transitions that explain a change; respect reduced-motion settings. | S4-P4-08, S9-P10 | script: scan_web, audit_browser; agent |
| behavior-08 | Keep tabs and filters in the URL so views are shareable and survive refresh. | Ephemeral UI state inside a modal that should not be shareable. | S5-P5-03, GW-44 | agent |
| behavior-09 | Style or hide default OS scrollbars on inner lists, and contain overscroll so an inner panel does not scroll the page behind it. | The page scrollbar itself; never hide it in a way that removes keyboard scrolling. | S2-P2-05, GW-37 | script: scan_web, audit_browser; agent |
| behavior-10 | Hide a section that does not apply. Show an empty state with a CTA only when the user can add the missing data; say what the user will get. | Upsell/cross-sell and locked features may show before the user can act, and may use color and repeat a CTA. | GW-23, GW-24, GW-25 | agent |

## Consistency and platform fit

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| consistency-01 | Make every screen feel like one app: same title treatment, row height, button shapes, capitalization, and spacing patterns. | Deliberate mode changes such as a canvas or presentation view. | S4-P4-01 | agent |
| consistency-02 | Reuse the existing component. Apply every change to all sibling pages and states, not just the screen in front of you. | A one-off screen with a documented reason. | S2-P2-10, GW-45 | agent |
| consistency-03 | Show logos instead of names where the brand mark is recognizable, with an accessible name and hover label. | Less-known brands or legal requirements need the name visible too. | S5-P5-10, GW-47 | agent |
| consistency-04 | Use monospace only for literal machine text: code, commands, IDs. Menus and dropdown options use the body font. | The whole product is a terminal or code editor. | GW-48 | agent |
| consistency-05 | Draw charts plainly: straight lines, square marks, and always show isolated points. | The brand's chart library already encodes data accurately; fix defaults rather than fighting it. | GW-49 | agent |

## Process and research

| ID | Rule and fix | Exceptions | Sources | Check |
| --- | --- | --- | --- | --- |
| process-01 | Study real products before designing a common screen. Look at three established examples and follow what they share. | Truly novel interactions; still test against user expectations. | S1-P1-09, GW-51, S9-P06 | agent |
| process-02 | Critique the screen, then delete more before showing it. Do a second deletion-only pass after the fixes. | Never delete required facts or features to make a screenshot look cleaner. | S1-P1-05, GW-52 | agent |
| process-03 | For a large redesign, sketch about three structurally different options in a design tool, then wait for a choice before coding. | Small fixes and single-component changes. | GW-50 | agent |
| process-04 | Use helpful design MCPs and product-research tools when they are available and permitted. | No installed tool, or project policy forbids external tools. | GW-51 | agent |
| process-05 | When removing UI, clean up obsolete plumbing and zombie code. | Keep an API used by another live client. | GW-53 | agent |
| process-06 | Apply rules with intent. Project and user rules win; deliberate deviations are fine when the developer can explain why. | None; document the exception instead of silently ignoring a rule. | S9-P01 | agent |
| process-07 | Name UI concepts precisely and look them up before prompting an agent, so you ask for the interaction you actually mean. | None. | S9-P13 | agent |
