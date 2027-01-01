# Android platform layer

Applies to Jetpack Compose and Material 3 UI (XML Views can use the same principles). Read the relevant generic rules in [rules.md](rules.md) first, then apply these native interpretations.

## Native exceptions (important)

- **System font and icons are valid.** Roboto/system typography and Material Symbols/`Icons` are normal on Android. `visual-13` ("change default generator font and icons") does not mean forcing a custom brand font or icon pack. It means replacing an unconsidered template choice.
- **Material 3 components are the design system.** Use `MaterialTheme` color roles, typography, shapes, and state layers rather than hardcoded hex colors and ad-hoc radii. Follow the project's own theme when it is more specific.
- **Do not import web-only mechanics.** No hamburger menu copied from a website, no URL filters on native-only screens, no hover-only affordances, no custom fake cursor. Use Android navigation, saved state/deep links, and touch/ripple semantics.
- **Accessibility is part of the platform.** Use the companion [`a11y-audit`](../../a11y-audit/SKILL.md) skill (installed next to this one) for detailed Compose semantics, touch target, and screen-reader checks. Do not duplicate or trim that coverage here. This reference needs that skill installed next to `ui-design`; when it is not, say that the detailed semantics checks were not run instead of guessing at them.

## Compose translation of the rules

### Copy and states

- Put user-facing strings in resources (`stringResource`) and format dates/numbers with Android locale formatters; keep one format everywhere (`copy-10`).
- Buttons name the action. Prefer `Text("Create account")` over "Submit"/"OK" in `Button`/`TextButton` (`copy-05`). Use a real `OutlinedTextField` label plus supporting/error text; don't rely on placeholder examples in the field (`copy-06`).
- Error states should state the cause and recovery action (`copy-13`). Use `Snackbar` for undo/off-screen outcomes or errors, not for a success the screen already shows (`behavior-06`). Do not use `Toast` as the default feedback.
- Avoid separator characters and decorative glyphs in labels (`copy-08`), hype copy (`copy-12`), and invented stats (`copy-11`).
- Empty states explain the value and only show an action if the user can add the data; locked/upsell states may differ (`behavior-10`). Keep one matching skeleton/placeholder state while loading, and do not flash an empty state mid-load (`behavior-05`).

### Visual

- Use Material color roles (`primary`, `onSurface`, `errorContainer`, etc.) and typography styles. Build hierarchy with type/weight before color (`visual-07`); keep a short type scale (`visual-14`).
- Avoid `Brush.horizontalGradient`/`verticalGradient`/`radialGradient`/`sweepGradient` for decorative card or button fills, and avoid colored `Modifier.shadow` glows (`visual-02`). Functional chart scales are the exception. Use elevation only where it communicates hierarchy.
- Use one icon family and consistent size/weight. Never use the `AutoAwesome`/sparkles symbol for AI actions; choose a semantic icon or a label (`visual-05`). Do not use emoji as navigation/action icons (`visual-04`).
- Use `Badge` for exceptions that must be noticed, not decoration (`hierarchy-01`). Avoid `Modifier.border` on nested cards; group with spacing/surface roles (`visual-09`). Use color for state/meaning, not decoration (`visual-07`).
- `rememberInfiniteTransition` pulsing indicators are candidates for removal unless the state is genuinely live (`visual-03`). Respect the system's animation scale/reduce-motion setting for motion (`behavior-07`).
- Preserve real photos; do not substitute drawn placeholders where a real product/place/person belongs (`visual-15`).

### Layout and geometry

- Use `Scaffold` content padding and insets; put padding on the container rather than repeating it on each child (`layout-06`). Use `Arrangement.spacedBy` / spacers to express grouping (`layout-01`), and place controls next to what they affect (`layout-02`).
- Use adaptive layouts/window size classes for tablets/foldables, not fixed phone widths. Keep primary content visible on a typical phone viewport and check narrow widths/font scale (`layout-03`, `layout-11`). Do not squeeze text with fixed heights/widths; allow wrap or scroll where appropriate.
- Align sibling controls to the same size/edges (`layout-07`), and share edges between stacked blocks/forms and tables (`layout-08`). Use Material shape tokens; when nesting a shape, inner radius = outer − gap (`layout-13`).
- Tables/data: keep names/dates/amounts/statuses from wrapping inside cells; size columns by content and give spare width to one flexible column (`layout-09`). Right-align numeric columns and use tabular figures via `fontFeatureSettings = "tnum"` where supported (`layout-12`). Prefer read-only text rows with edit affordance over a bordered `TextField` in every cell (`visual-10`).
- Reserve state space for loading/selection so rows/buttons do not jump; don't change font weight on selection (`layout-10`). Keep hover/highlight semantics for pointer/desktop Android without making them the only cue.
- Full-row click: make the row `Modifier.clickable` with a proper `Role.Button`/link semantics or use a `ListItem`/clickable container; keep inner controls independent and expose a visible/ripple cue before activation (`behavior-02`). Use ripple/state layers rather than hover-only cues.

### Navigation and interaction

- Do not nest dialogs. Use one `AlertDialog`/`ModalBottomSheet`; for a second step, navigate, replace content, or use inline expansion (`behavior-01`). A confirmation may sit over a destructive flow only when unavoidable.
- One filled `Button` per screen/action group (`hierarchy-02`); use `TextButton`/`OutlinedButton`/`FilledTonalButton` for quieter actions. Do not add arrow glyphs to button labels; trailing chevrons belong to navigable list rows (`hierarchy-03`).
- Keep screen state through configuration changes with `rememberSaveable`/`SavedStateHandle`; for deep links and shareable views, use navigation deep links rather than a URL query string (`behavior-08` adapted).
- Contain nested scrolling/overscroll (`NestedScrollView`, `Modifier.nestedScroll`) so an inner list does not unexpectedly scroll the page behind it (`behavior-09`). Touch platforms normally hide scrollbars; do not add permanent scrollbar chrome.
- Motion: animate state changes (expand/collapse, selection, reorder), not every item's entrance. Respect system animation settings (`behavior-07`).
- Number only real steps (`copy-09`); do not add decorative `01`, `02` labels in text.

### Consistency and process

- Reuse theme components and apply fixes across sibling screens and states (`consistency-01`, `consistency-02`). Show recognizable brand logos with content descriptions and labels (`consistency-03`).
- Use monospace only for code/IDs/machine output (`consistency-04`). Draw charts without decorative smoothing: straight segments, square points, isolated points visible (`consistency-05`).
- Study Material 3 and real Android apps before redesigning a common screen (`process-01`); for large redesigns sketch structurally different options and wait for a choice (`process-03`). When removing a composable/state, remove dead callbacks/view-model plumbing too (`process-05`).
- Follow project rules and explicit user choices (`process-06`); name structures precisely before prompting (`process-07`).

## Accessibility guardrails

Preserve semantics, `contentDescription` (or `null` for decorative icons only), state descriptions, focus order, heading semantics, keyboard/D-pad support, touch targets (Material recommends 48dp minimum), contrast, and font-scale behavior. Do not remove a clickable wrapper's semantics to fix a visual finding. Use `skills/a11y-audit` for the full audit.

## Android tooling

```bash
# Advisory static scan on Compose sources (<skill-dir> is this skill's folder, <project> the app)
python3 <skill-dir>/scripts/scan_compose_ui.py --json <project>/app/src/main/java

# Only copy and visual-05 candidates
python3 <skill-dir>/scripts/scan_compose_ui.py --only copy-05,visual-05 <project>/app/src

# Fail CI once candidates are triaged/zero
python3 <skill-dir>/scripts/scan_compose_ui.py --strict <project>/app/src
```

The scanner understands common Kotlin/Compose text patterns (`Text`, `Button`, `stringResource` literals, brushes, symbols, `rememberInfiniteTransition`, `Toast`). It cannot see runtime layout, semantics, or design-system overrides — verify findings in context and render the screen. It also does not resolve string resources: a label such as `Text(stringResource(R.string.submit))` gets no `copy-05` candidate even when the resource says "Submit", so review resource-backed labels separately.
