# Web platform layer

Applies to HTML/CSS/JS, React/Vue/Svelte and other web UI. The generic rules in [rules.md](rules.md) apply here unless a browser or accessibility constraint below overrides them.

## Web-specific interpretation

### Copy and semantics

- Use a real `<label for>` for every input. Do not put instructions only in `placeholder` (it disappears and looks like an example — see P07). Use `aria-describedby` for an error; set `aria-invalid` and keep the error next to the field.
- Button text should name the action. Submit buttons are not automatically "Submit": use the action ("Send invoice", "Create workspace").
- Keep headings in order (`h1` → `h2` → `h3`) and do not use a visual eyebrow as the only heading text. All-caps styling via CSS still reads as normal text to assistive tech, so fix the visible copy too.
- Use one term per concept in labels, errors, empty states, and navigation. Do not surface `userId`, internal status codes, or table names.

### Visual

- Color tokens should carry roles (`--text-muted`, `--danger`, `--accent`). Do not use a color only to convey state; pair it with text or an icon. Use type size/weight for hierarchy first.
- Prefer flat surfaces. If a gradient is functionally required (chart scale, scroll fade), keep it functional and respect `prefers-reduced-motion` and contrast. A colored shadow/glow is still `visual-02`; a neutral elevation shadow is not.
- Use one icon library/weight and set `aria-hidden="true"` on decorative SVGs. Replace sparkle/auto-awesome icons with a semantic icon or a word. Do not use emoji as controls.
- Visible borders: start with none or one; never nest card-in-card borders. Table rows can use a quiet separator. Use a colored left border only for a real color key, never as a card accent.
- Avoid the default warm-cream + italic serif + terracotta button look unless the brand genuinely calls for it. Choose type and iconography deliberately; an intentional system-font stack is valid.

### Hierarchy and actions

- One filled primary button per view. Secondary actions use text/outline styles. Keep destructive routine links neutral; make them red only at the confirmation step.
- A link navigates; a button acts. Do not use `div` with a click handler. If a whole row is clickable, make one real link/button cover the row, keep nested controls independent, and expose focus. Do not wrap interactive controls inside a link.
- Do not add arrows to button copy. Use a chevron only for a row that opens a detail view and an external-link icon for links that leave the app, with an accessible label.

### Layout and geometry

- Use a shared page container (CSS grid/flex or a `Container` component) and consistent side padding. Let content use available width before truncating; use a readable max-width only for editorial text, and cap short forms/cards. Use container queries or narrow viewport tests before wrapping.
- Put padding on the parent, not repeated on every child. Choose one alignment per section; align sibling controls to the same height/width. Stacked sections and forms share column edges; if a table below is edited by a form above, align fields to table columns.
- Tables: size columns from content, give extra width to one flexible column, keep names/dates/amounts/statuses on one line (`white-space: nowrap` where appropriate, with a real fallback for narrow widths). Right-align numeric columns, use `font-variant-numeric: tabular-nums`, consistent decimals. Do not put a bordered input in every row: show text with a caret and reveal the border on hover/focus.
- Reserve loading/error/selected space with fixed proportions or min-height. Give `img`/`video`/`iframe` width and height (or `aspect-ratio`) and never change font-weight on selection. Use `scrollbar-gutter: stable` where a scrollbar appearing would shift content.
- Nested radii: inner radius ≈ outer radius − gap. Use `calc()` tokens rather than guessing.
- Do not squeeze text into a fixed-width box. Use `min-width: 0` with care, test 320–360 px and zoomed text, and avoid `overflow: hidden` as a first fix.

### Interaction and state

- Do not put a modal inside a modal. Use `<dialog>` for a single modal; for a second step prefer inline progression, a popover, or replacing the dialog content. Keep focus trapped and restored per WCAG; Escape closes unless destructive confirmation is required.
- Full-row click: hover and focus-visible styles must be visible before hover on keyboard; row surface highlight reinforces it. The target must not rely on hover alone (touch/keyboard).
- Use one skeleton that mirrors the final layout. Do not chain skeletons or show an empty state while data is still loading.
- Show success in place. Use a toast only for background completion, undo, or something off-screen; do not use it for a form that visibly updated.
- Tabs and filters should update the URL (`URLSearchParams` + `history.pushState`/`replaceState`; restore on `popstate`). Keep shareable state; avoid putting temporary modal state in the URL.
- Style scrollbars with `scrollbar-width`/`scrollbar-color` or `::-webkit-scrollbar` where supported. Never hide the page's scrollbar in a way that breaks keyboard scrolling. Use `overscroll-behavior: contain` on inner scroll panels; reserve overlay scrollbars if they cause shift.
- Motion: transition state changes, respect `prefers-reduced-motion`, and do not fade every block in. A fade on a loaded row may be enough; avoid animated entrance choreography for every section.
- Hide a section that does not apply rather than showing empty chrome. An empty state says what the user will get and offers a CTA only when the user can create the missing data; upsell/locked-feature exceptions can show before action.
- Use `:focus-visible` outlines. Never remove focus outlines to make a card cleaner.

### Consistency

- Reuse existing design-system components. Apply a fix to all sibling pages, states, and responsive variants. Keep titles, row heights, button shapes, capitalization, and spacing consistent.
- Show recognizable brand logos with an accessible name (`aria-label` and a visible hover/focus name), not just a tooltip. Keep a text label for less-known brands.
- Monospace only for literal machine text (code, IDs, commands); menus and body use the body font.
- Charts: straight lines, square marks, and isolated single data points must be visible. Do not use smoothed curves that imply data between points.

## Accessibility guardrails (WCAG 2.2)

Do not remove labels, accessible names, roles, keyboard handlers, focus indicators, `aria-live` regions, or reduced-motion handling while fixing slop. Preserve target size (at least 24×24 CSS px; prefer 44×44 for primary touch targets), contrast, text resize/zoom, and keyboard order. When a visual fix conflicts with accessibility, the accessible behavior wins; find another visual fix.

## Web tooling

`<skill-dir>` is the folder this skill is installed in. `<project>` is the user's project. The script path is skill-relative; the target path is in the project:

```bash
# Static candidate scan (advisory)
python3 <skill-dir>/scripts/scan_web.py --json --only visual-02,copy-05 <project>/src/

# Strict mode: non-zero if any candidate remains (use in CI after triage)
python3 <skill-dir>/scripts/scan_web.py --strict <project>/src/
```

Browser measurement: load the page, run the script in the page, then call `window.__uiAudit()`. It reports computed candidates and facts (viewport, fonts, overflow, alignment, nested radii, CTAs, hit coverage), not a pass/fail verdict.

```js
// DevTools console: paste <skill-dir>/scripts/audit_browser.js, then:
window.__uiAudit();
```

A Node/Playwright harness should register it once, before the first navigation, with `page.addInitScript({ path: '<skill-dir>/scripts/audit_browser.js' })` (Puppeteer: `page.evaluateOnNewDocument` with the file's contents, since it takes source text, not a path). That runs it in every document the page loads, so `window.__uiAudit` survives a link, a form post or `page.goto`. `page.addScriptTag` adds it to the current document only: a harness that uses it must call it again after every document load. Either way, check `await page.evaluate(() => typeof window.__uiAudit === 'function')` before `page.evaluate(() => window.__uiAudit())`, and re-inject if it is false. Client-side route or tab changes and viewport resizes keep the document, so they need no re-injection. The skill's own test suite (`extras/test/run_tests.py`) uses headless Chrome without adding a browser dependency to the skill.

**False-positive reminders:** gradients that visualize data, shadows that are neutral elevation, hidden scrollbars that still support keyboard scrolling, hover-only states inside touch-first layouts, and deliberate brand palettes. Confirm visually and in code before changing.
