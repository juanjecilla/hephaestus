# iOS platform layer

Applies to SwiftUI (and the same principles for UIKit). Read the relevant generic rules in [rules.md](rules.md), then apply these HIG/native interpretations.

## Native exceptions (important)

- **SF Pro and SF Symbols are native, not "default slop."** `visual-13` does not require replacing the system font or SF Symbols. Use Dynamic Type styles and the SF Symbols set; choose symbols that carry meaning.
- **Android/web patterns do not transplant cleanly.** Do not add a custom back button, hamburger menu, custom modal toast, hover-only cue, or web-style query-string filters to a native iOS screen. Use `NavigationStack`, sheets, and platform state.
- **System materials and controls are allowed.** Standard navigation bars, lists, segmented controls, sheets, and `.regularMaterial` convey platform affordances. Use them consistently instead of rebuilding everything from scratch. Background beige/serif templates still apply to custom themes, not to system defaults.
- **Accessibility is part of the platform.** Use Apple's HIG accessibility guidance and Xcode's Accessibility Inspector/VoiceOver for VoiceOver, Dynamic Type, and contrast checks. The companion `a11y-audit` skill is Android/Compose-specific, so do not apply its TalkBack/Compose mechanics to iOS. Preserve these behaviors when removing visual noise.

## SwiftUI translation of the rules

### Copy and states

- Buttons name the exact action (`Button("Send invite")`, not `Button("OK")`) and keep a visible label (`copy-05`). Use `LocalizedStringKey`/String Catalog for user copy and format dates/numbers with `FormatStyle` consistently (`copy-10`).
- Use visible labels for inputs, with `.accessibilityLabel`/hint where needed; do not put example text only in a prompt/placeholder (`copy-06`). Error text should state the cause and recovery action (`copy-13`).
- Remove separator characters from labels (`copy-08`), invented placeholder stats (`copy-11`), hype copy (`copy-12`), and automatic greetings in content views (`copy-14`). Number only real steps (`copy-09`).
- Use `ContentUnavailableView`/equivalent for empty states with a clear next action only when the user can add the data (`behavior-10`). Use one placeholder/redacted skeleton that mirrors the final content; avoid switching through multiple skeletons or showing an empty state while loading (`behavior-05`).
- Do not build a custom toast/banner for a success already visible in place (`behavior-06`); use alerts/snackbar-like feedback for undo, errors, or background outcomes.

### Visual

- Use semantic colors (`Color.primary`, `.secondary`, `Color(.systemRed)`, asset roles). Color only for meaning; prefer Dynamic Type size/weight for hierarchy first (`visual-07`). Keep the type scale short (`visual-14`).
- Avoid `LinearGradient`/`RadialGradient`/`AngularGradient`/`MeshGradient` decorations and colored `.shadow(color:)` glows on cards/buttons (`visual-02`); neutral elevation/materials are fine. Functional chart gradients are the exception.
- Do not use the `sparkles` SF Symbol (or variants like `sparkles.rectangle.stack`, `wand.and.sparkles`) for AI actions (`visual-05`). Use a semantic SF Symbol with a label, or the action word. Avoid decorative icons that carry no information or action (`visual-06`). Use one symbol weight/variant and avoid emoji as controls (`visual-04`).
- Use badges (`.badge`) only for exceptions the user must notice (`hierarchy-01`). Avoid nested bordered cards and decorative strokes; group with spacing and surface hierarchy (`visual-09`). Use color roles for state, not decoration (`visual-07`).
- `.symbolEffect(.pulse, options: .repeating)` and `repeatForever` opacity/scale pulses are candidates unless tied to a real live state (`visual-03`). Respect `@Environment(\.accessibilityReduceMotion)` and keep motion with a purpose (`behavior-07`).
- Keep real `Image`/asset photography; do not substitute drawn stand-ins where real product/place/person imagery belongs (`visual-15`).

### Layout and geometry

- Put padding on container stacks rather than every child (`layout-06`); use spacing and section gaps for proximity (`layout-01`). Place controls next to what they change (`layout-02`).
- Use `NavigationStack`, `TabView`, `safeAreaInset`, and layout stacks; don't hardcode phone widths. Test narrow widths (e.g. iPhone SE class), landscape, split view, and large Dynamic Type (`layout-03`, `layout-11`). Primary content should be visible without decorative hero pushing it below the fold.
- Align edges (`alignment: .leading`) consistently; make sibling controls share sizes (`layout-07`). Stacked blocks and forms share the same horizontal edges; align controls with the table/grid columns below (`layout-08`). Use `RoundedRectangle(cornerRadius:)`/`UnevenRoundedRectangle`; nested radius = outer − gap (`layout-13`).
- Lists/tables: do not truncate or wrap critical names, dates, amounts, or statuses in a cell if it hides meaning; size columns to content and let one column flex (`layout-09`). Right-align numeric columns and use `.monospacedDigit()`/`.numeric` text styles so digits line up (`layout-12`). Avoid repeated bordered `TextField`s in every row; show values with an edit affordance (`visual-10`).
- Reserve space for loading/selection with fixed row heights/min frames; avoid font-weight changes on selection. Give `Image` aspect ratios/frames to avoid jumps (`layout-10`). Use `.redacted(reason: .placeholder)` for one skeleton.
- Whole-row navigation: use a real `NavigationLink`/`Button` row (`.contentShape(Rectangle())`) with a visible chevron or row affordance; never make hover the only cue (`behavior-02`). On iPad pointer hover, add hover highlighting as reinforcement (`behavior-03` applies where hover exists).

### Navigation and interaction

- Never stack a `.sheet` on top of another modal or put a modal inside a modal. Use push navigation, replace the sheet's content, or inline disclosure for the second step (`behavior-01`). A destructive alert over a flow is the narrow exception.
- One `.borderedProminent` primary button per view/action group; use `.bordered`, `.borderless`, or plain styles for secondary actions (`hierarchy-02`). Do not put arrow glyphs in button labels; use `NavigationLink` chevrons or `arrow.up.right` on external links (`hierarchy-03`).
- Tabs/filters: keep selection state in the view model/`@SceneStorage`/navigation path; for shareable/deep-linked destinations use Universal Links/navigation paths instead of URLs (`behavior-08` adapted). Use `List` selection/segmented controls where native.
- Lists scroll natively; do not add fake scrollbars. Use `ScrollView` inside sheets/lists carefully so scroll gestures do not fight (`behavior-09` adapted).
- Use familiar controls before custom gesture-only UI. Swipe actions, context menus, and toolbar actions should have discoverable alternatives where needed. Do not hide the only action behind a long press.
- Motion: use transitions for state changes (`matchedGeometryEffect`, `.contentTransition`), avoid staging fade-in of every row, and honor Reduce Motion (`behavior-07`). Respect Reduce Transparency/Increase Contrast where relevant.

### Consistency and process

- Reuse components/view modifiers and apply fixes to sibling screens and states (`consistency-01`, `consistency-02`). Keep one icon family (SF Symbols) and one type scale.
- Recognizable brands: show the logo with an accessible label and visible name where the brand is less known (`consistency-03`). Monospace only for code/IDs/machine messages (`consistency-04`). Charts: straight lines, square marks, always show isolated points; don't smooth away real values (`consistency-05`).
- Study HIG and real iOS apps before designing standard screens (`process-01`). For large redesigns sketch ~3 structurally different options and wait for a choice (`process-03`). Remove dead state/models/modifiers along with removed UI (`process-05`). Follow project/user rules over generic rules (`process-06`); name UI concepts precisely (`process-07`).

## Accessibility guardrails

Preserve VoiceOver labels/traits/hints, reading order, Dynamic Type (support at least large accessibility sizes), contrast, 44×44 pt minimum touch targets, focus, Reduce Motion, and Switch Control/keyboard access. Decorative images/symbols should be hidden from accessibility only when truly decorative; actionable icons need labels. Never replace a real `Button` with a tap gesture that loses button semantics.

## iOS tooling

```bash
# Advisory static scan on Swift sources (<skill-dir> is this skill's folder, <project> the app)
python3 <skill-dir>/scripts/scan_swiftui.py --json <project>/App/

# Only sparkle and gradient candidates
python3 <skill-dir>/scripts/scan_swiftui.py --only visual-05,visual-02 <project>/App/

# Fail CI once candidates are triaged/zero
python3 <skill-dir>/scripts/scan_swiftui.py --strict <project>/App/
```

The scanner recognizes common SwiftUI text, symbol, gradient, shadow, and animation patterns. It does not compile SwiftUI or render screens; verify every candidate against the HIG, project design system, and actual states. Build/simulator checks remain with the project's existing tooling.
