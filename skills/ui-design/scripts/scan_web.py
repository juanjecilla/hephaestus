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
# (one level of nested braces) and plain characters. The alternatives start with different
# characters, so the match cannot backtrack exponentially, and a plain character is never `<`,
# so an opener with no `>` stops at the next tag instead of rescanning the rest of the input.
BUTTON_OPEN_TAG = r"<(?:button|Button)\b(?:\"[^\"]*\"|'[^']*'|\{(?:[^{}]|\{[^{}]*\})*\}|[^<>\"'{}])*>"
BUTTON_TAG_RE = re.compile(BUTTON_OPEN_TAG)
# The text starts and ends on a non-space character, so the whitespace quantifiers around it never
# overlap: the text group is `[^\s<{]` then anything, then one `[^\s<{]`. A `\s*([^<{]+?)\s*` form let
# three quantifiers claim the same whitespace and backtracked cubically on a run of blank lines.
BUTTON_TEXT_RE = re.compile(BUTTON_OPEN_TAG + r"\s*([^\s<{](?:[^<{]*[^\s<{])?)\s*<")
# A tag opener for mask_markup_comments: `<`, a letter, the rest of the name, then a delimiter.
# The lookahead keeps `<aaaa...` from retrying the name at each of its characters.
TAG_NAME_RE = re.compile(r"<[A-Za-z][\w.:-]*(?=[\s/>])")
# A JSX comment child, `{/* ... */}`: the brace is masked with the comment, the closing `}` is not.
JSX_COMMENT_OPEN_RE = re.compile(r"\{\s*/\*")
# The characters each context of the masker can act on; a run of anything else is copied at once.
TEXT_STOP_RE = re.compile(r"[<{/]")
TAG_STOP_RE = re.compile(r"[<>\"'{/]")
EXPRESSION_STOP_RE = re.compile(r"[{}\"'`/]")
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


def _blank(text: str) -> str:
    return re.sub(r"[^\n]", " ", text)


def _after_indent(text: str, index: int) -> bool:
    """Whether only spaces and tabs stand between the line start and `index`."""
    while index > 0 and text[index - 1] in " \t":
        index -= 1
    return index == 0 or text[index - 1] == "\n"


class _UnclosedTag(Exception):
    """A quote, string or `{` in a tag runs to the end of the file: the tag is not a tag."""


class MarkupMasker:
    """One left-to-right pass that blanks comments in web sources. See mask_markup_comments."""

    def __init__(self, text: str) -> None:
        self.text = text
        self.out: list[str] = []

    def run(self) -> str:
        text, n = self.text, len(self.text)
        read_tags = True
        i = 0
        while i < n:
            i = self._copy_run(i, TEXT_STOP_RE)
            if i >= n:
                break
            if text.startswith("<!--", i):
                i = self._mask_until(i, "-->", 4)
            elif text.startswith("/*", i) and _after_indent(text, i):
                i = self._mask_until(i, "*/", 2)
            elif text.startswith("//", i) and _after_indent(text, i):
                i = self._mask_line(i)
            elif (jsx := JSX_COMMENT_OPEN_RE.match(text, i)) is not None:
                i = self._mask_until(i, "*/", jsx.end() - i)
            elif read_tags and (opener := TAG_NAME_RE.match(text, i)) is not None:
                mark = len(self.out)
                try:
                    self.out.append(opener.group(0))
                    i = self._tag(opener.end())
                except _UnclosedTag:
                    # Read the rest as text, once: with tags off nothing after it is read twice.
                    del self.out[mark:]
                    read_tags = False
                    self.out.append("<")
                    i += 1
            else:
                self.out.append(text[i])
                i += 1
        return "".join(self.out)

    def _copy_run(self, start: int, stops: re.Pattern) -> int:
        """Copy everything before the next character in `stops`, and return its index."""
        match = stops.search(self.text, start)
        stop = len(self.text) if match is None else match.start()
        if stop > start:
            self.out.append(self.text[start:stop])
        return stop

    def _mask_until(self, start: int, close: str, skip: int) -> int:
        """Blank from `start` through `close`, or to the end of the file when it never comes."""
        end = self.text.find(close, start + skip)
        stop = len(self.text) if end == -1 else end + len(close)
        self.out.append(_blank(self.text[start:stop]))
        return stop

    def _mask_line(self, start: int) -> int:
        end = self.text.find("\n", start)
        stop = len(self.text) if end == -1 else end
        self.out.append(_blank(self.text[start:stop]))
        return stop

    def _copy_until(self, start: int, close: str) -> int:
        end = self.text.find(close, start + 1)
        if end == -1:
            raise _UnclosedTag
        self.out.append(self.text[start : end + 1])
        return end + 1

    def _tag(self, i: int) -> int:
        """Copy a tag's attributes, blanking comments outside quoted values. Returns where it ends.

        It ends after its `>`, or at a `<` that cannot be inside it (the tag was never closed, and
        that `<` is read next as text). Either way nothing before the returned index is read again.
        """
        text, n = self.text, len(self.text)
        while i < n:
            i = self._copy_run(i, TAG_STOP_RE)
            if i >= n:
                break
            char = text[i]
            if char == ">":
                self.out.append(">")
                return i + 1
            if char == "<":
                return i
            if char in "\"'":
                i = self._copy_until(i, char)  # an HTML attribute value: kept verbatim
            elif char == "{":
                i = self._expression(i)
            elif text.startswith("/*", i) and text[i - 1].isspace():
                # JSX allows a comment between attributes; `accept=image/*` is a value, not one.
                i = self._mask_until(i, "*/", 2)
            elif text.startswith("//", i) and _after_indent(text, i):
                i = self._mask_line(i)
            else:
                self.out.append(char)
                i += 1
        return n

    def _expression(self, i: int) -> int:
        """Copy a `{...}` attribute expression, nested braces included, blanking its JS comments."""
        text, n = self.text, len(self.text)
        depth = 0
        while i < n:
            i = self._copy_run(i, EXPRESSION_STOP_RE)
            if i >= n:
                break
            char = text[i]
            if char in "\"'`":
                i = self._js_string(i)
                continue
            if text.startswith("/*", i):
                i = self._mask_until(i, "*/", 2)
                continue
            if text.startswith("//", i):
                i = self._mask_line(i)
                continue
            self.out.append(char)
            i += 1
            if char == "{":
                depth += 1
            elif char == "}":
                depth -= 1
                if depth == 0:
                    return i
        raise _UnclosedTag

    def _js_string(self, start: int) -> int:
        """Copy a JS string literal. A quoted one ends at its line; a template may span lines."""
        text, n = self.text, len(self.text)
        quote = text[start]
        i = start + 1
        while i < n and text[i] != quote:
            if text[i] == "\n" and quote != "`":
                break
            i += 2 if text[i] == "\\" else 1
        if i >= n:
            raise _UnclosedTag
        stop = i + 1 if text[i] == quote else i
        self.out.append(text[start:stop])
        return stop


def mask_markup_comments(content: str) -> str:
    """Blank commented-out markup, keeping every newline so line numbers and columns stay put.

    One pass, left to right. What each context masks and keeps:

    ==========================  ===============================================  ==================
    Context                     Masked (blanked to spaces, newlines kept)        Kept verbatim
    ==========================  ===============================================  ==================
    Text outside a tag          `<!-- ... -->`; JSX `{/* ... */`; a `/* ... */`  everything else,
                                or `// ...` that starts a line (after spaces     string literals
                                and tabs only: a mid-line `//` is usually a URL) and mid-line `//`
    Inside a tag `<name ...>`   `/* ... */` between attributes; a `//` line      quoted values
                                                                                 `"..."`, `'...'`
    `{...}` in a tag (any       JS `/* ... */` and `// ...`                      JS strings
    brace depth)                                                                 `"` `'` and `` ` ``
    ==========================  ===============================================  ==================

    Invariants:

    1. The output has the input's length and its newlines at the same offsets, so a finding read
       from the masked copy keeps its line and column.
    2. A comment is masked from its opener to its own terminator and no further: a block stops at
       the first `*/` (`/* */` never nests). An unterminated comment runs to the end of the file,
       as a browser reads it.
    3. Linear time: each character is read once, and a run with nothing to act on is copied whole. A tag that meets a `<` before its `>` ends there
       and that `<` is read next, so nothing is rescanned. The one exception is a quote, JS string
       or `{` in a tag that never closes: the tag is dropped and the rest of the file is read again
       as text with tag reading off, so that happens at most once.

    Known limit: JSX text nested in an expression is not lexed as JSX, so the apostrophe in
    `render={() => <p>Don't</p>}` opens a JS string that runs to the end of its line.
    """
    return MarkupMasker(content).run()


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    lines = read_lines(path)
    file_suffix = path.suffix.lower()
    content = "\n".join(lines)
    # Button candidates are read from this copy, so commented-out markup never becomes a finding.
    # Style sheets have no buttons, so they are not masked.
    masked = mask_markup_comments(content) if file_suffix in MARKUP_OR_SCRIPT else content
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
