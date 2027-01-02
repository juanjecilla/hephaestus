#!/usr/bin/env python3
"""Advisory static scan for web UI sources (HTML, CSS, JS/TS/JSX/Vue/Svelte).

Finds high-confidence *candidates* for ui-design rules. It does not render the
page and cannot judge whether a candidate is an intentional exception. Always
confirm in the browser and against project rules before editing.

Examples:
  python3 scripts/scan_web.py src/
  python3 scripts/scan_web.py --json --only visual-02,copy-05 src/
  python3 scripts/scan_web.py --strict src/   # exit 1 if any candidate remains
"""

from __future__ import annotations

import re
from pathlib import Path

from _common import (
    check_copy_patterns,
    clean_text,
    line_evidence,
    read_lines,
    record,
    run_scan,
    segments_in_quotes,
    truncate,
    v_button_match,
)

TOOL = "scan_web.py"
SUFFIXES = {
    ".html",
    ".htm",
    ".jsx",
    ".tsx",
    ".js",
    ".ts",
    ".mjs",
    ".cjs",
    ".vue",
    ".svelte",
    ".astro",
    ".css",
    ".scss",
    ".sass",
    ".less",
}
RULES = {
    "behavior-07",
    "behavior-09",
    "copy-05",
    "copy-07",
    "copy-08",
    "copy-09",
    "copy-11",
    "copy-12",
    "copy-13",
    "copy-14",
    "visual-01",
    "visual-02",
    "visual-03",
    "visual-05",
    "visual-11",
}
MARKUP_OR_SCRIPT = SUFFIXES - {".css", ".scss", ".sass", ".less"}
STYLE_SUFFIXES = {".css", ".scss", ".sass", ".less"}

COMMENT_RE = re.compile(r"^\s*(?://|/\*|\*|<!--)")
CLASS_ATTR_RE = re.compile(r"\b(?:class|className)\s*=\s*(?:\"[^\"]*\"|'[^']*')")
COPY_FRAGMENT_RE = re.compile(r">([^<>]+)<")
TAILWIND_COLOR_RE = re.compile(
    r"\bborder-(?:red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|"
    r"violet|purple|fuchsia|pink|rose|slate|gray|zinc|neutral|stone)-\d{2,3}\b"
    r"|\bborder-\[#[0-9a-fA-F]{3,8}\]"
)
GRADIENT_RE = re.compile(
    r"(?:linear|radial|conic)-gradient\s*\("
    r"|\bbg-(?:gradient|linear|radial|conic)(?:-|\b)"
    r"|background(?:-image)?\s*:[^;{}]*gradient\s*\(",
    re.IGNORECASE,
)
PULSE_RE = re.compile(
    r"\banimate-(?:pulse|ping)\b"
    r"|animation(?:-name)?\s*:[^;{}]*(?:pulse|ping|blink|throb|breathe)\b"
    r"|@keyframes\s+(?:pulse|ping|blink|throb|breathe)\b",
    re.IGNORECASE,
)
FADE_RE = re.compile(
    r"\banimate-(?:in|fade|zoom-in|slide-in)\b"
    r"|\bfade-in\b"
    r"|animation(?:-name)?\s*:[^;{}]*(?:fade-?in|slide-?in|zoom-?in|reveal)\b"
    r"|@keyframes\s+(?:fade-?in|slide-?in|zoom-?in|reveal)\b",
    re.IGNORECASE,
)
SPARKLE_RE = re.compile(
    r"\b(?:Icon)?Sparkles?\b"
    r"|\bauto_awesome\b"
    r"|\blucide-[a-z0-9-]*sparkle[a-z0-9-]*\b"
    r"|data-lucide=[\"']sparkles?[\"']"
    r"|wand-magic-sparkles",
    re.IGNORECASE,
)
GRID_BG_RE = re.compile(
    r"\b(?:bg-grid|grid-bg|bg-dots|dot-grid|grid-pattern)\b"
    r"|repeating-(?:linear|radial)-gradient\s*\(",
    re.IGNORECASE,
)
HIDE_SCROLLBAR_RE = re.compile(
    r"scrollbar-width\s*:\s*none"
    r"|\b(?:scrollbar-hide|no-scrollbar|hide-scrollbar)\b",
    re.IGNORECASE,
)
CSS_ACCENT_RE = re.compile(
    r"border-left\s*:\s*(?!0(?:px)?\b)(?:[2-9]|\d{2,})px\b"
    r"|borderLeft\s*:\s*['\"]?\s*(?:[2-9]|\d{2,})px",
    re.IGNORECASE,
)
TAILWIND_ACCENT_RE = re.compile(r"\bborder-l-(?:[2-9]|\d{2,})\b")
TAILWIND_TINY_CAPS_RE = re.compile(
    r"\buppercase\b.*\btracking-(?:wide|wider|widest|\[[^\]]+\]).*\btext-(?:xs|\[(?:9|10|11|12)px\])"
    r"|\btext-(?:xs|\[(?:9|10|11|12)px\]).*\buppercase\b.*\btracking-(?:wide|wider|widest|\[[^\]]+\])"
)
SSR_OBJECT_CAPS_RE = re.compile(
    r"textTransform\s*:\s*['\"]uppercase['\"].*letterSpacing|letterSpacing.*textTransform\s*:\s*['\"]uppercase['\"]"
)
# An opening <button>/<Button> tag, up to its real closing `>`. Attribute values may hold
# `>` (`onClick={() => save()}`), so the tag is read as quoted strings, `{...}` expressions
# (one level of nested braces) and plain characters. The three alternatives start with
# different characters, so the match is linear and cannot backtrack exponentially.
BUTTON_OPEN_TAG = r"<(?:button|Button)\b(?:\"[^\"]*\"|'[^']*'|\{(?:[^{}]|\{[^{}]*\})*\}|[^>\"'{}])*>"
BUTTON_TAG_RE = re.compile(BUTTON_OPEN_TAG)
# The text starts and ends on a non-space character, so the whitespace quantifiers around it never
# overlap: the text group is `[^\s<{]` then anything, then one `[^\s<{]`. A `\s*([^<{]+?)\s*` form let
# three quantifiers claim the same whitespace and backtracked cubically on a run of blank lines.
BUTTON_TEXT_RE = re.compile(BUTTON_OPEN_TAG + r"\s*([^\s<{](?:[^<{]*[^\s<{])?)\s*<")
# Masking invariant, for mask_markup_comments (every alternative below holds to it):
#   1. Text inside a tag is never masked. A tag (`<name ...>`) is matched whole, quoted attribute
#      values included, and returned unchanged, so `<button title="<!-- x -->">` keeps its button.
#   2. A comment is masked only from its opener to its own terminator, never past it: a block
#      body stops at the first `*/`, as a JS lexer does (`/* */` never nests). An unterminated
#      comment runs to the end of the file, as in a browser, and that one scan consumes the rest
#      of the file, so later openers are not rescanned.
#   3. Matching is linear: line starts take horizontal whitespace only (`[ \t]`), so a run of
#      blank lines is never rescanned from each of its newlines.
# String literals outside a tag are not tokenised; a comment marker inside one is still masked.
TAG_SPAN = (
    r"<[A-Za-z][\w.:-]*"
    r"(?:\"[^\"]*\"|'[^']*'|\{(?:[^{}]|\{[^{}]*\})*\}|[^<>\"'{}])*>"
)
# Comments that can hold markup which is not rendered: `<!-- ... -->`, JSX `{/* ... */}`, and
# block or line comments that start a line. A `//` mid-line is left alone: it is usually a URL.
MARKUP_COMMENT_RE = re.compile(
    rf"(?P<tag>{TAG_SPAN})"
    r"|<!--[\s\S]*?(?:-->|\Z)"
    r"|\{\s*/\*(?:(?!\*/)[\s\S])*(?:\*/|\Z)"
    r"|(?m:^[ \t]*/\*[\s\S]*?(?:\*/|\Z))"
    r"|(?m:^[ \t]*//[^\n]*)"
)
ARIA_LABEL_RE = re.compile(r"\baria-label\s*=\s*[\"']([^\"']+)[\"']", re.IGNORECASE)
INPUT_TAG_RE = re.compile(r"<input\b[^>]*>", re.IGNORECASE)
ATTR_RE = re.compile(r"\b([a-zA-Z:-]+)\s*=\s*[\"']([^\"']*)[\"']")
def display_fragments(line: str, file_suffix: str) -> list[str]:
    """Extract display-like copy from a source line, avoiding most code."""
    if file_suffix in STYLE_SUFFIXES:
        return []
    if COMMENT_RE.match(line):
        return []
    stripped = line.strip()
    if not stripped:
        return []
    if re.match(r"^(?:import|export\s+\*|use\s+\w+|package|pragma)\b", stripped):
        return []

    cleaned = CLASS_ATTR_RE.sub("", stripped)
    fragments: list[str] = []
    for value in segments_in_quotes(cleaned, "\"'`"):
        if len(value.strip()) >= 2:
            fragments.append(value)

    for match in COPY_FRAGMENT_RE.finditer(cleaned):
        value = match.group(1)
        if not value.strip().startswith("{"):
            fragments.append(value)

    # Plain JSX/template text on its own line.
    if (
        len(stripped) >= 2
        and not any(token in stripped for token in ("<", ">", "{", "}", "=", ";", "(", ")"))
        and not stripped.startswith(("//", "/*", "*", "<!--"))
    ):
        fragments.append(stripped)

    return [f for f in fragments if f.strip()]


def _blank_comment(match: re.Match) -> str:
    if match.group("tag") is not None:
        return match.group(0)  # a tag is kept verbatim, its quoted markers included
    return re.sub(r"[^\n]", " ", match.group(0))


def mask_markup_comments(content: str) -> str:
    """Blank commented-out markup, keeping every newline so line numbers and columns stay put."""
    return MARKUP_COMMENT_RE.sub(_blank_comment, content)


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    lines = read_lines(path)
    file_suffix = path.suffix.lower()
    content = "\n".join(lines)
    # Button candidates are read from this copy, so commented-out markup never becomes a finding.
    masked = mask_markup_comments(content)
    masked_lines = masked.split("\n")

    for number, line in enumerate(lines, 1):
        if not line.strip() or COMMENT_RE.match(line):
            continue

        # visual-01: colored/thick left-border accent.
        if CSS_ACCENT_RE.search(line):
            record(findings, seen, "visual-01", path, number, line_evidence(line))
        elif TAILWIND_ACCENT_RE.search(line) and TAILWIND_COLOR_RE.search(line):
            record(findings, seen, "visual-01", path, number, line_evidence(line))

        # visual-02: decorative gradients/glows.
        if GRADIENT_RE.search(line):
            lowered = line.lower()
            if not ("mask" in lowered and "background" not in lowered):
                record(findings, seen, "visual-02", path, number, line_evidence(line))

        # visual-03: pulsing/looping fake-live indicators.
        if PULSE_RE.search(line):
            record(findings, seen, "visual-03", path, number, line_evidence(line))

        # behavior-07: fade-in/entrance animation patterns.
        if FADE_RE.search(line):
            record(findings, seen, "behavior-07", path, number, line_evidence(line))

        # visual-05: sparkle icon references.
        if SPARKLE_RE.search(line):
            record(findings, seen, "visual-05", path, number, line_evidence(line))

        # visual-11: decorative grid backgrounds.
        if GRID_BG_RE.search(line):
            record(findings, seen, "visual-11", path, number, line_evidence(line))

        # behavior-09: hidden scrollbars.
        if HIDE_SCROLLBAR_RE.search(line):
            record(findings, seen, "behavior-09", path, number, line_evidence(line))

        # copy-07: tiny tracked uppercase labels (Tailwind / CSS-in-JS).
        if TAILWIND_TINY_CAPS_RE.search(line) or SSR_OBJECT_CAPS_RE.search(line):
            record(findings, seen, "copy-07", path, number, line_evidence(line))

        # copy-05: vague button labels.
        if file_suffix in MARKUP_OR_SCRIPT:
            code_line = masked_lines[number - 1]
            for match in BUTTON_TEXT_RE.finditer(code_line):
                label = clean_text(match.group(1))
                if v_button_match(label):
                    record(findings, seen, "copy-05", path, number, f'button label "{label}"')
            # Icon-only buttons have no text child, so the aria-label is read from the tag itself.
            for tag_match in BUTTON_TAG_RE.finditer(code_line):
                tag = tag_match.group(0)
                for attr_match in ARIA_LABEL_RE.finditer(tag):
                    label = clean_text(attr_match.group(1))
                    if v_button_match(label):
                        record(findings, seen, "copy-05", path, number, f'aria-label "{label}"')
            for input_match in INPUT_TAG_RE.finditer(code_line):
                attrs = {k.lower(): v for k, v in ATTR_RE.findall(input_match.group(0))}
                if attrs.get("type", "").lower() == "submit":
                    label = clean_text(attrs.get("value", ""))
                    if v_button_match(label):
                        record(findings, seen, "copy-05", path, number, f'input value "{label}"')

        # copy-*: only inspect display-like fragments.
        if file_suffix in MARKUP_OR_SCRIPT:
            fragments = display_fragments(line, file_suffix)
            for fragment in fragments:
                for rule in (
                    "copy-08",
                    "copy-09",
                    "copy-11",
                    "copy-12",
                    "copy-13",
                    "copy-14",
                ):
                    check_copy_patterns(
                        line,
                        rule,
                        path,
                        number,
                        findings,
                        seen,
                        text=fragment,
                        include_separators=True,
                        include_zero_pad=True,
                    )

    # copy-07: CSS block with uppercase + letter-spacing (a styled eyebrow).
    for match in re.finditer(r"([^{}]{1,120})\{([^{}]*text-transform\s*:\s*uppercase[^{}]*)\}", content, re.I):
        declarations = match.group(2)
        if re.search(r"letter-spacing\s*:", declarations, re.I):
            selector = clean_text(match.group(1))
            if selector.startswith("@"):
                continue
            # The match begins at the preceding newlines; count lines from the selector.
            selector_start = match.start(1) + len(match.group(1)) - len(match.group(1).lstrip())
            line_no = content.count("\n", 0, selector_start) + 1
            record(
                findings,
                seen,
                "copy-07",
                path,
                line_no,
                f"{selector} {{ {truncate(declarations, 120)} }}",
            )

    # copy-05 for button tags that span lines (attributes on their own lines). The line loop
    # only sees one line at a time. Single-line matches were reported above, so only matches
    # that cross a newline are added here.
    if file_suffix in MARKUP_OR_SCRIPT:
        for match in BUTTON_TEXT_RE.finditer(masked):
            if "\n" not in match.group(0):
                continue
            label = clean_text(match.group(1))
            if v_button_match(label):
                line_no = content.count("\n", 0, match.start()) + 1
                record(findings, seen, "copy-05", path, line_no, f'button label "{label}"')
        for tag_match in BUTTON_TAG_RE.finditer(masked):
            if "\n" not in tag_match.group(0):
                continue
            for attr_match in ARIA_LABEL_RE.finditer(tag_match.group(0)):
                label = clean_text(attr_match.group(1))
                if v_button_match(label):
                    line_no = content.count("\n", 0, tag_match.start()) + 1
                    record(findings, seen, "copy-05", path, line_no, f'aria-label "{label}"')

    # behavior-09: CSS rule hiding webkit scrollbars.
    for match in re.finditer(
        # A zero dimension is `0`, `0.0` or `0px` exactly: `0.5em` and `0.75rem` keep the bar visible.
        # The property name is anchored so `max-width: 0` and `border-width: 0` do not count.
        r"::-webkit-scrollbar[^{}]*\{[^{}]*(?:display\s*:\s*none|(?<![-\w])(?:width|height)\s*:\s*0+(?:\.0+)?(?:px)?(?![\w.%]))[^{}]*\}",
        content,
        re.I,
    ):
        line_no = content.count("\n", 0, match.start()) + 1
        record(findings, seen, "behavior-09", path, line_no, match.group(0))

    return findings


def main() -> int:
    return run_scan(
        tool=TOOL,
        description=__doc__ or "Advisory web UI scanner",
        suffixes=SUFFIXES,
        scan_file=scan_file,
        implemented_rules=RULES,
    )


if __name__ == "__main__":
    raise SystemExit(main())
