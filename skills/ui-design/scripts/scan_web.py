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

import bisect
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
# Files whose top level is script code (JSX allowed); the rest of MARKUP_OR_SCRIPT is markup at top level.
SCRIPT_SUFFIXES = {".js", ".ts", ".jsx", ".tsx", ".mjs", ".cjs"}
# Script files that cannot hold JSX: in them `<Type>value` is a type assertion.
NO_JSX_SUFFIXES = {".ts"}

CLASS_ATTR_RE = re.compile(r"\b(?:class|className)\s*=\s*(?:\"[^\"]*\"|'[^']*')")
COPY_FRAGMENT_RE = re.compile(r">([^<>]+)<")
TAILWIND_COLOR_RE = re.compile(
    r"\bborder-(?:red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|"
    r"violet|purple|fuchsia|pink|rose|slate|gray|zinc|neutral|stone)-\d{2,3}\b"
    r"|\bborder-\[#[0-9a-fA-F]{3,8}\]"
)
# A declaration value is read at most 512 characters past its property name: an unbounded `[^;{}]*`
# rescanned the rest of the line from every `background:` or `animation:` in it (quadratic).
GRADIENT_RE = re.compile(
    r"(?:linear|radial|conic)-gradient\s*\("
    r"|\bbg-(?:gradient|linear|radial|conic)(?:-|\b)"
    r"|background(?:-image)?\s*:[^;{}]{0,512}gradient\s*\(",
    re.IGNORECASE,
)
PULSE_RE = re.compile(
    r"\banimate-(?:pulse|ping)\b"
    r"|animation(?:-name)?\s*:[^;{}]{0,512}(?:pulse|ping|blink|throb|breathe)\b"
    r"|@keyframes\s+(?:pulse|ping|blink|throb|breathe)\b",
    re.IGNORECASE,
)
FADE_RE = re.compile(
    r"\banimate-(?:in|fade|zoom-in|slide-in)\b"
    r"|\bfade-in\b"
    r"|animation(?:-name)?\s*:[^;{}]{0,512}(?:fade-?in|slide-?in|zoom-?in|reveal)\b"
    r"|@keyframes\s+(?:fade-?in|slide-?in|zoom-?in|reveal)\b",
    re.IGNORECASE,
)
SPARKLE_RE = re.compile(
    r"\b(?:Icon)?Sparkles?\b"
    r"|\bauto_awesome\b"
    r"|\blucide-[a-z0-9-]{0,64}sparkle"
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
# copy-07 tokens. Each is searched on its own in one element's segment of the line (see tiny_caps), in
# any order: chaining them with `.*` retried every combination across every element of a minified line.
TINY_CAPS_UPPERCASE_RE = re.compile(r"\buppercase\b")
TINY_CAPS_TRACKING_RE = re.compile(r"\btracking-(?:wide|wider|widest|\[[^\][]+\])")
TINY_CAPS_SIZE_RE = re.compile(r"\btext-(?:xs|\[(?:9|10|11|12)px\])")
SSR_UPPERCASE_RE = re.compile(r"textTransform\s*:\s*['\"]uppercase['\"]")
SSR_LETTER_SPACING_RE = re.compile(r"\bletterSpacing\b")
# An opening <button>/<Button> tag is found by MarkupMasker, which reads attribute values and `{...}`
# expressions at any brace depth (`onClick={() => { if (a) { b() } }}`); a fixed-depth pattern could not.
BUTTON_NAME_RE = re.compile(r"<(?:button|Button)(?=[\s/>])")
# The label after a button's `>`. It starts and ends on a non-space character, so the whitespace
# quantifiers around it never overlap: a `\s*([^<{]+?)\s*` form let three quantifiers claim the same
# whitespace and backtracked cubically on a run of blank lines.
BUTTON_LABEL_RE = re.compile(r"\s*([^\s<{](?:[^<{]*[^\s<{])?)\s*<")
# Inside a JS string in text, a tag is not parsed: a button there ends at its first `>`, or is not one
# if a `<` comes first. Each search stops at the next `<`, so nothing is read twice.
FLAT_TAG_END_RE = re.compile(r"[<>]")
# A tag opener for mask_markup_comments: `<`, a letter, the rest of the name, then a delimiter.
# The lookahead keeps `<aaaa...` from retrying the name at each of its characters.
TAG_NAME_RE = re.compile(r"<[A-Za-z][\w.:-]*(?=[\s/>])")
# A JSX comment child, `{/* ... */}`: the brace is masked with the comment, the closing `}` is not.
JSX_COMMENT_OPEN_RE = re.compile(r"\{\s*/\*")
# The characters each context of the masker can act on; a run of anything else is copied at once.
TEXT_STOP_RE = re.compile(r"[<{/\"'`]")
TAG_STOP_RE = re.compile(r"[<>\"'{/]")
EXPRESSION_STOP_RE = re.compile(r"[{}\"'`/]")
# behavior-09: a declaration block that hides a WebKit scrollbar. A zero dimension is `0`, `0.0` or `0px`
# exactly (`0.5em` and `0.75rem` keep the bar visible), and the property name is anchored so `max-width: 0`
# and `border-width: 0` do not count.
# The whole pseudo-element only: `::-webkit-scrollbar-button` or `-thumb` hidden leaves the bar on screen.
SCROLLBAR_SELECTOR_RE = re.compile(r"::-webkit-scrollbar(?![-\w])", re.IGNORECASE)
SCROLLBAR_HIDDEN_RE = re.compile(
    r"display\s*:\s*none|(?<![-\w])(?:width|height)\s*:\s*0+(?:\.0+)?(?:px)?(?![\w.%])", re.IGNORECASE
)
UPPERCASE_DECL_RE = re.compile(r"text-transform\s*:\s*uppercase", re.IGNORECASE)
LETTER_SPACING_DECL_RE = re.compile(r"letter-spacing\s*:", re.IGNORECASE)
ARIA_LABEL_RE = re.compile(r"\baria-label\s*=\s*[\"']([^\"']+)[\"']", re.IGNORECASE)
# An <input> ends at its `>`, or gives up at the next `<`, so `<input <input ...` is not rescanned.
INPUT_TAG_RE = re.compile(r"<input\b[^<>]*>", re.IGNORECASE)
# An attribute name starts after a non-name character, so `a-a-a-...` is not retried at each `-`.
ATTR_RE = re.compile(r"(?<![\w:-])([a-zA-Z:-]+)\s*=\s*[\"']([^\"']*)[\"']")
def display_fragments(line: str, file_suffix: str) -> list[str]:
    """Extract display-like copy from a source line, avoiding most code."""
    if file_suffix in STYLE_SUFFIXES:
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

    # Plain JSX/template text on its own line. The line is already comment-masked, so a line that
    # still starts with `//` or `*` is text in its dialect (HTML prose), not a comment.
    if len(stripped) >= 2 and not any(token in stripped for token in ("<", ">", "{", "}", "=", ";", "(", ")")):
        fragments.append(stripped)

    return [f for f in fragments if f.strip()]


def css_blocks(content: str):
    """Yield `(selector_start, open_brace, close_brace)` for each `selector { declarations }` block.

    Only innermost blocks count (no brace in the declarations), as `[^{}]*\\{[^{}]*\\}` would read them,
    but each block is read once: the file is walked brace by brace, so a long selector list or an
    unclosed `{` costs one pass instead of one search per selector.
    """
    start = 0
    opened = None
    selector_start = 0
    for brace in re.finditer(r"[{}]", content):
        if brace.group(0) == "{":
            selector_start, opened = start, brace.start()
        elif opened is not None:
            yield selector_start, opened, brace.start()
            opened = None
        start = brace.end()


def tiny_caps(line: str) -> bool:
    """Whether one element on the line styles tiny tracked uppercase text (copy-07).

    The line is cut at each `<`, so each segment holds one tag and the text after it, and the three
    Tailwind tokens must all be in the same segment: classes of two elements never combine, and
    `className={cn("uppercase tracking-wide", "text-xs")}` still counts. A CSS-in-JS object needs
    `textTransform: 'uppercase'` and `letterSpacing` in one segment. Every search is linear.
    """
    for segment in line.split("<"):
        if (
            TINY_CAPS_UPPERCASE_RE.search(segment)
            and TINY_CAPS_TRACKING_RE.search(segment)
            and TINY_CAPS_SIZE_RE.search(segment)
        ):
            return True
        if SSR_UPPERCASE_RE.search(segment) and SSR_LETTER_SPACING_RE.search(segment):
            return True
    return False


def _blank(text: str) -> str:
    return re.sub(r"[^\n]", " ", text)


# What may stand before a quote that opens a JS string in text: an operator or an opening bracket.
# After anything else (a letter, `>`, `.`), a quote is prose: the apostrophe in `<p>Don't</p>`.
JS_STRING_PRECEDERS = set("=(,:[{;?!&|+")
# Before a JSX tag opener in script code, the same, plus the `>` or `}` that ends a previous element
# or expression. After a name, `<` is a comparison or a type argument (`a <b`, `useState<string>`).
JSX_TAG_PRECEDERS = JS_STRING_PRECEDERS | set(">}")
# Elements that never have children, so an opening tag without `/>` does not enter JSX children.
VOID_ELEMENTS = {
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
}
# The two dialects MarkupMasker reads; see the table in mask_markup_comments.
SCRIPT = "script"
MARKUP = "markup"
# Stylesheet dialects for mask_css_comments: plain CSS has only `/* */`; SCSS and Less add `//` line
# comments; indented Sass also ends a `/*` comment where the indentation does.
CSS = "css"
SCSS = "scss"
SASS = "sass"
STYLE_DIALECTS = {".css": CSS, ".scss": SCSS, ".less": SCSS, ".sass": SASS}
# A `<script>` whose type is a template holds markup; one with another non-JS type (JSON, an import
# map) holds no comments at all and is copied as is.
SCRIPT_TYPE_RE = re.compile(r"""\btype\s*=\s*["']?([^"'\s>]+)""", re.IGNORECASE)
STYLE_LANG_RE = re.compile(r"""\blang\s*=\s*["']?(scss|sass|less)\b""", re.IGNORECASE)
JS_SCRIPT_TYPES = {
    "", "module", "text/javascript", "application/javascript", "text/babel", "text/jsx", "text/typescript",
    "text/ecmascript", "application/ecmascript",
}
# The scheme of a URL written bare in code ends right before its `//` (`http://`): a look-back of at
# most 32 characters, so each `//` costs a bounded amount.
URL_SCHEME_BEFORE_RE = re.compile(r"[A-Za-z][\w+.-]{0,30}:$")
# An Astro component's frontmatter: a `---` fence on the first line, code up to the next one.
FRONTMATTER_OPEN_RE = re.compile(r"---[ \t]*\n")
FRONTMATTER_CLOSE_RE = re.compile(r"\n---[ \t]*(?:\n|$)")


def _after_indent(text: str, index: int) -> bool:
    """Whether only spaces and tabs stand between the line start and `index`."""
    while index > 0 and text[index - 1] in " \t":
        index -= 1
    return index == 0 or text[index - 1] == "\n"


class _UnclosedTag(Exception):
    """A quote, string or `{` in a tag runs to the end of the file: the tag is not a tag."""


class MarkupMasker:
    """One left-to-right pass that blanks comments in web sources. See mask_markup_comments."""

    def __init__(
        self, text: str, mode: str = SCRIPT, unclosed_raw: frozenset[str] = frozenset(), jsx: bool = True
    ) -> None:
        self.text = text
        self.mode = mode
        # Script mode: whether `<name` can open a JSX element at all. A `.ts` file has no JSX, so
        # `<HTMLInputElement>el` is a type assertion there, never an element.
        self.jsx = jsx
        self.out: list[str] = []
        # (start, end) of every opening <button>/<Button> tag outside a comment, `>` included.
        self.buttons: list[tuple[int, int]] = []
        self.tag_closed = False
        # Past this offset no `/` is read as a regex literal: one opened before it found no close on
        # its line, and trying again from each later `/` of that line would rescan it.
        self.no_regex_until = -1
        # Script mode: how many JSX elements are open. At 0 the text is code, inside one it is JSX text.
        self.depth = 0
        # Names of raw-text elements (`style`, `script`) whose closing tag is known to be absent.
        # A spliced <script> body ends at the first `</script`, so none is left in it: a <script>
        # inside one is read as a plain tag, and splicing never nests more than once.
        self.unclosed_raw: set[str] = set(unclosed_raw)

    # -- what the code before a position is, read from the masked output (comments are blank there) --

    def _code_tail(self) -> str:
        """The emitted output up to its last non-space character, or "" at the start of the file.

        Comments are already blanks in the output, so in `= /* x */ "<!--"` the quote follows `=`
        and opens a string. Only the trailing blank chunks are walked back over, and the next character
        emitted is not blank, so each chunk is walked back over at most once.
        """
        for chunk in reversed(self.out):
            stripped = chunk.rstrip()
            if stripped:
                return stripped
        return ""

    def _expression_can_start(self, extra: set[str] | frozenset[str] = frozenset()) -> bool:
        """Whether an expression may start here: after an operator, an opening bracket, `=>` or `return`."""
        tail = self._code_tail()
        if not tail:
            return bool(extra)  # the start of the file: a tag may open there, a string or regex not
        before = tail[-1]
        if before in JS_STRING_PRECEDERS or before in extra:
            return True
        if before == ">":
            return tail.endswith("=>")
        return tail.endswith("return") and (len(tail) == 6 or not (tail[-7].isalnum() or tail[-7] in "_$"))

    def _regex_end(self, start: int) -> int | None:
        """Where the regex literal opening at `start` ends (after its closing `/`), or None.

        A `/` opens one only where an expression can start (the rule for quotes: after an operator,
        an opening bracket, `=>` or `return`); after a name, a number or `)` it is division. The
        body honours `\\` escapes and `[...]` classes, where `/` does not close, and must close on
        its line: if it does not, the `/` is division after all, and no later `/` on that line is
        tried again.
        """
        text, n = self.text, len(self.text)
        if start < self.no_regex_until or text.startswith(("/*", "//"), start):
            return None
        if not self._expression_can_start():
            return None
        i = start + 1
        in_class = False
        while i < n and text[i] != "\n":
            char = text[i]
            if char == "\\":
                i += 2
                continue
            if char == "[":
                in_class = True
            elif char == "]":
                in_class = False
            elif char == "/" and not in_class:
                return i + 1
            i += 1
        self.no_regex_until = i
        return None

    def _line_comment_in_code(self, i: int) -> bool:
        """Whether the `//` at `i` in script text opens a line comment.

        In code (no JSX element open) it does anywhere on the line, except right after a URL scheme
        (`http://`); in JSX text only at a line start, where it is almost always a comment that lost
        its braces, while `<p>a // b</p>` is text.
        """
        if _after_indent(self.text, i):
            return True
        if self.depth > 0:
            return False
        return URL_SCHEME_BEFORE_RE.search(self.text, max(0, i - 32), i) is None

    def _block_comment_in_code(self, i: int) -> bool:
        """Whether the `/*` at `i` in script text opens a block comment.

        In code it does wherever it stands (`foo(); /* x`, `a = b/* c */;`): outside a string or
        a regex, JS has no other reading of `/*`. In JSX text only at a line start.
        """
        return self.depth == 0 or _after_indent(self.text, i)

    def run(self) -> str:
        text, n = self.text, len(self.text)
        script = self.mode == SCRIPT
        read_tags = True
        i = 0
        fence = None if script else FRONTMATTER_OPEN_RE.match(text)
        close = FRONTMATTER_CLOSE_RE.search(text, fence.end() - 1) if fence else None
        if close is not None:
            # Astro frontmatter is a script, fenced by `---` lines.
            i = self._splice(3, close.start(), SCRIPT, prefix=text[:3])
        while i < n:
            i = self._copy_run(i, TEXT_STOP_RE)
            if i >= n:
                break
            if text.startswith("<!--", i):
                i = self._mask_until(i, "-->", 4)
            elif script and text.startswith("/*", i) and self._block_comment_in_code(i):
                i = self._mask_until(i, "*/", 2)
            elif script and text.startswith("//", i) and self._line_comment_in_code(i):
                i = self._mask_line(i)
            elif (jsx := JSX_COMMENT_OPEN_RE.match(text, i)) is not None:
                i = self._mask_until(i, "*/", jsx.end() - i)
            elif script and text[i] in "\"'`" and self._expression_can_start():
                i = self._text_js_string(i)
            elif script and text[i] == "/" and (end := self._regex_end(i)) is not None:
                # `s.replace(/<!--/g, "")`: a regex literal is copied whole, so nothing in it opens a
                # comment or a tag.
                self.out.append(text[i:end])
                i = end
            elif script and read_tags and text.startswith("</", i) and self.depth > 0:
                # A closing tag or fragment ends one JSX element.
                self.depth -= 1
                self.out.append("</")
                i += 2
            elif script and read_tags and text.startswith("<>", i) and self._jsx_can_open():
                self.depth += 1
                self.out.append("<>")
                i += 2
            elif (
                read_tags
                and (opener := TAG_NAME_RE.match(text, i)) is not None
                and (not script or self._jsx_can_open())
            ):
                mark = len(self.out)
                try:
                    self.out.append(opener.group(0))
                    start, i = i, self._tag(opener.end())
                    if self.tag_closed:
                        if BUTTON_NAME_RE.match(text, start):
                            self.buttons.append((start, i))
                        i = self._after_open_tag(opener.group(0)[1:], start, i)
                except _UnclosedTag:
                    # Read the rest as text, once: with tags off nothing after it is read twice.
                    del self.out[mark:]
                    read_tags = False
                    self.out.append("<")
                    i += 1
            elif not read_tags and (opener := BUTTON_NAME_RE.match(text, i)) is not None:
                # Tags are off after an unclosed one: a button still ends at its first `>`, or is not
                # one if a `<` comes first. The search stops at that `<`, so nothing is read twice.
                close = FLAT_TAG_END_RE.search(text, opener.end())
                if close is not None and close.group(0) == ">":
                    self.buttons.append((i, close.end()))
                self.out.append("<")
                i += 1
            else:
                self.out.append(text[i])
                i += 1
        return "".join(self.out)

    def _jsx_can_open(self) -> bool:
        """Script mode: whether a `<` here opens a JSX element rather than comparing or typing."""
        return self.jsx and (self.depth > 0 or self._expression_can_start(JSX_TAG_PRECEDERS))

    def _after_open_tag(self, name: str, start: int, end: int) -> int:
        """After an opening tag that closed at `end`: enter its body. Returns where reading goes on.

        A `<style>` body is CSS and a `<script>` body (in markup) is script: each is masked by the
        pass for its dialect, up to its closing tag, and spliced in, so no marker in it is read by
        the rules of the markup around it. In script mode a JSX element that is neither
        self-closing nor void opens JSX text.
        """
        text = self.text
        lowered = name.lower()
        self_closing = text[start:end].rstrip(">").rstrip().endswith("/")
        if self.mode == SCRIPT and not self_closing and lowered not in VOID_ELEMENTS:
            self.depth += 1  # its closing tag, spliced body or not, takes it back
        raw = lowered == "style" or (lowered == "script" and self.mode == MARKUP)
        if self_closing or not raw or lowered in self.unclosed_raw:
            return end
        closer = re.compile(r"</" + lowered + r"(?=[\s/>])", re.IGNORECASE).search(text, end)
        if closer is None and self.mode == SCRIPT:
            # No closing tag anywhere after it: looked for once per file, then read as JSX text.
            self.unclosed_raw.add(lowered)
            return end
        body_end = len(text) if closer is None else closer.start()
        tag = text[start:end]
        if lowered == "style":
            lang = STYLE_LANG_RE.search(tag)
            dialect = STYLE_DIALECTS.get("." + lang.group(1).lower(), CSS) if lang else CSS
            self.out.append(mask_css_comments(text[end:body_end], dialect))
            return body_end
        kind = SCRIPT_TYPE_RE.search(tag)
        script_type = kind.group(1).lower() if kind else ""
        if script_type in JS_SCRIPT_TYPES:
            return self._splice(end, body_end, SCRIPT)
        if "template" in script_type or "html" in script_type:
            return self._splice(end, body_end, MARKUP)
        self.out.append(text[end:body_end])  # JSON, an import map: no comments to read
        return body_end

    def _splice(self, start: int, end: int, mode: str, prefix: str = "") -> int:
        """Mask `text[start:end]` as a document of its own in `mode` and append it. Returns `end`."""
        if prefix:
            self.out.append(prefix)
        inner = MarkupMasker(self.text[start:end], mode, frozenset({"script"}))
        self.out.append(inner.run())
        self.buttons.extend((s + start, e + start) for s, e in inner.buttons)
        return end

    def _flat_buttons(self, start: int, end: int, segment: str | None = None) -> None:
        """Record buttons opening in `text[start:end]`, each ending at its first `>` before a `<`.

        `segment`, when given, is the masked copy of that range: it is searched instead, so a
        button inside a comment there is not recorded.
        """
        source, base = (self.text, 0) if segment is None else (segment, start)
        for opener in BUTTON_NAME_RE.finditer(source, start - base, end - base):
            close = FLAT_TAG_END_RE.search(source, opener.end(), end - base)
            if close is not None and close.group(0) == ">":
                self.buttons.append((opener.start() + base, close.end() + base))

    def _text_js_string(self, start: int) -> int:
        """Copy a JS string that sits in text (`const marker = "<!--";`), so its contents mask nothing.

        A quoted string ends at its quote or its line, a template at its backtick or the file's end.
        Markup in it (`el.innerHTML = '<button>OK</button>'`) is still searched for buttons.
        """
        text, n = self.text, len(self.text)
        quote = text[start]
        i = start + 1
        while i < n and text[i] != quote:
            if text[i] == "\n" and quote != "`":
                break
            i += 2 if text[i] == "\\" else 1
        stop = min(n, i + 1 if i < n and text[i] == quote else i)
        if quote == "`":
            # A template is embedded CSS or markup: its own comments are masked, and its buttons are
            # read from that masked copy.
            segment = mask_template_comments(text, start, stop)
            self.out.append(segment)
            self._flat_buttons(start, stop, segment)
            return stop
        self.out.append(text[start:stop])
        # Markup in the string is read as the browser would read it once inserted: an HTML comment
        # in it holds no button.
        cursor = start
        while cursor < stop:
            comment = text.find("<!--", cursor, stop)
            self._flat_buttons(cursor, stop if comment == -1 else comment)
            if comment == -1:
                break
            end = text.find("-->", comment + 4, stop)
            cursor = stop if end == -1 else end + 3
        return stop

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
        self.tag_closed = False
        while i < n:
            i = self._copy_run(i, TAG_STOP_RE)
            if i >= n:
                break
            char = text[i]
            if char == ">":
                self.out.append(">")
                self.tag_closed = True
                return i + 1
            if char == "<":
                return i
            if char in "\"'":
                i = self._copy_until(i, char)  # an HTML attribute value: kept verbatim
            elif char == "{":
                # JSX passed as a prop (`footer={<button>OK</button>}`) is markup too. Its buttons
                # are read flat from the masked expression, so a commented-out one stays out.
                mark, start = len(self.out), i
                i = self._expression(i)
                self._flat_buttons(start, i, "".join(self.out[mark:]))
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
            if char == "/" and (end := self._regex_end(i)) is not None:
                # `/\{/.test(x)`: a brace in a regex literal is not an expression brace.
                self.out.append(text[i:end])
                i = end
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
        self.out.append(mask_template_comments(text, start, stop) if quote == "`" else text[start:stop])
        return stop


# What mask_template_comments acts on: a comment opener of embedded CSS, JS or markup.
TEMPLATE_STOP_RE = re.compile(r"/\*|//|<!--")


def mask_template_comments(text: str, start: int, stop: int) -> str:
    """`text[start:stop]`, a template literal, with the comments of the CSS or markup it embeds blanked.

    A `/* ... */` or `<!-- ... -->` is masked when it closes inside the template; an opener with
    no close before the backtick is text (a template holding only `<!--`). A `//` is masked to its line end (and no
    further than the template) only at a line start, as in JSX text: `url(//cdn)` and
    `http://x` mid-line stay. One pass: once a closer is missing, later openers of that kind are
    not searched again.
    """
    out: list[str] = []
    missing: set[str] = set()
    i = start
    while i < stop:
        found = TEMPLATE_STOP_RE.search(text, i, stop)
        if found is None:
            out.append(text[i:stop])
            break
        out.append(text[i : found.start()])
        i = found.start()
        opener = found.group(0)
        if opener == "//":
            if _after_indent(text, i):
                end = text.find("\n", i, stop)
                j = stop if end == -1 else end
                out.append(_blank(text[i:j]))
            else:
                j = i + 2
                out.append(opener)
            i = j
            continue
        close = "*/" if opener == "/*" else "-->"
        end = -1 if close in missing else text.find(close, i + len(opener), stop)
        if end == -1:
            missing.add(close)
            out.append(opener)
            i += len(opener)
        else:
            out.append(_blank(text[i : end + len(close)]))
            i = end + len(close)
    return "".join(out)


# What the CSS comment masker acts on: a comment opener, a string quote, or an unquoted `url(`.
CSS_STOP_RE = re.compile(r"/[*/]|[\"']|(?<![\w-])url\(\s*(?![\s\"'])", re.IGNORECASE)


def _line_indent(text: str, index: int) -> int:
    """The width of the leading spaces and tabs of the line holding `index`."""
    start = text.rfind("\n", 0, index) + 1
    end = start
    while end < len(text) and text[end] in " \t":
        end += 1
    return end - start


def _sass_comment_end(text: str, start: int) -> int:
    """Where an indented-Sass `/*` comment at `start` ends: after its `*/`, or before the first later
    non-blank line indented no deeper than the comment's own line. One pass over the comment."""
    indent = _line_indent(text, start)
    line_end = text.find("\n", start)
    close = text.find("*/", start + 2, len(text) if line_end == -1 else line_end)
    if close != -1:
        return close + 2
    while line_end != -1:
        next_start = line_end + 1
        next_end = text.find("\n", next_start)
        line = text[next_start : len(text) if next_end == -1 else next_end]
        if line.strip() and len(line) - len(line.lstrip(" \t")) <= indent:
            return line_end
        close = line.find("*/")
        if close != -1:
            return next_start + close + 2
        line_end = next_end
    return len(text)


def mask_css_comments(text: str, dialect: str = CSS) -> str:
    """Blank stylesheet comments in `text`, keeping its length and newlines. See mask_markup_comments.

    Plain CSS has only `/* ... */` (a `//` is text there: `a //b` is a descendant selector typo, not
    a comment). SCSS and Less add `//` to the end of the line, and a `/*` inside one opens nothing
    (`// shared by components/*`). Indented Sass ends a `/*` comment at `*/` or where the
    indentation does. In every dialect a quoted string (`content: "/*"`) is kept whole and, as in
    CSS, ends at its quote or at the end of its line; an unquoted `url(...)` (`url(//cdn/a.png)`,
    `url(a/*b)`) is kept whole up to its `)` or its line end. An unterminated `/*` runs to the
    end. One pass.
    """
    out: list[str] = []
    n = len(text)
    i = 0
    while i < n:
        stop = CSS_STOP_RE.search(text, i)
        if stop is None:
            out.append(text[i:])
            break
        out.append(text[i : stop.start()])
        i = stop.start()
        token = stop.group(0)
        if token == "/*":
            if dialect == SASS:
                j = _sass_comment_end(text, i)
            else:
                close = text.find("*/", i + 2)
                j = n if close == -1 else close + 2
            out.append(_blank(text[i:j]))
        elif token == "//":
            if dialect == CSS:
                out.append("/")  # the second `/` may still open a `/*`
                j = i + 1
            else:
                end = text.find("\n", i)
                j = n if end == -1 else end
                out.append(_blank(text[i:j]))
        elif token in ("'", '"'):
            j = i + 1
            while j < n and text[j] not in (token, "\n"):
                j += 2 if text[j] == "\\" else 1
            j = min(n, j + 1 if j < n and text[j] == token else j)
            out.append(text[i:j])
        else:
            # An unquoted url(...): a URL token, whose `//` or `/*` is part of the address.
            j = stop.end()
            while j < n and text[j] not in ")\n":
                j += 2 if text[j] == "\\" else 1
            j = min(n, j + 1 if j < n and text[j] == ")" else j)
            out.append(text[i:j])
        i = j
    return "".join(out)


def mask_markup_comments(content: str, mode: str = SCRIPT) -> str:
    """Blank commented-out markup, keeping every newline so line numbers and columns stay put.

    One pass, left to right, driven by the dialect of the context it is in. Each context masks only
    its own comment forms; the markers of every other dialect are inert text in it. A file starts
    in the context of its suffix (see `scan_file`), and a `<style>` or `<script>` body is handed to
    the pass of its own dialect and spliced back in.

    Dialect table (what opens a comment, what is a string, what is inert):

    ====================  =========================================  ===================  ====================
    Context               Comments (masked, newlines kept)           Strings (kept whole)  Inert inside it
    ====================  =========================================  ===================  ====================
    markup: .html .htm    `<!-- ... -->`; `{/* ... */}` (Astro)      quoted attribute     `//`, `/*`, quotes
    .vue .svelte .astro                                              values in a tag      and `/` in text
    top level
    tag `<name ...>`      `/* */` between attributes (after a        `"..."`, `'...'`     `<!--`, `//` mid-line
    (both modes)          space); a `//` line
    `{...}` in a tag      JS `/* */` and `// ...` anywhere           JS strings, regex    `<!--`
    script code: .js .ts  `//` anywhere (not right after a URL       JS strings and       `<!--` in a string,
    .jsx .tsx .mjs .cjs,  scheme); `/*` anywhere; `<!-- ... -->`;    regex literals,      regex or comment
    <script> body,        `{/* */}`                                  where an expression
    Astro frontmatter                                                can start
    JSX text (inside an   `//` and `/*` at a line start only;        same as code         `//`, `/*` mid-line
    element, script)      `<!-- -->`; `{/* */}`                                           (`<p>a // b</p>`)
    template literal      `/* */` and `<!-- -->` that close before   the template itself  an unclosed opener;
    `` `...` `` (script)  the backtick; `//` at a line start                              `//` mid-line
    <style> body, .css    `/* ... */`                                `"..."`, `'...'`;    `//`, `<!--`, `-->`
                                                                     unquoted `url(...)`
    <style lang=scss|     `/* ... */`; `// ...` to the line end      as .css              `<!--`; a `/*` in a
    less>, .scss .less                                                                    `//` comment
    .sass (indented)      as .scss; `/*` also ends where the         as .css              as .scss
                          indentation does
    ====================  =========================================  ===================  ====================

    Invariants:

    1. The output has the input's length and its newlines at the same offsets, so a finding read
       from the masked copy keeps its line and column.
    2. A comment is masked from its opener to its own terminator and no further: a block stops at
       the first `*/` (`/* */` never nests in JS or CSS). An unterminated comment runs to the end of
       its context (the file, or the `<style>`/`<script>` body it is in). What follows a closed
       comment on its line is live code.
    3. A comment opener inside a string is text. In script text, a quote opens a JS string only
       where an expression can start: after an operator or opening bracket (`= ( , : [ { ; ? ! & |
       +`), `=>` or `return`, judged on the masked output so a comment before it does not count,
       so `const marker = "<!--";` masks nothing while the apostrophe in `<p>Don't <!-- x --></p>`
       stays prose. A quoted string ends at its quote or its line, a template at its backtick or
       the end of the file. Markup text lexes no strings at all.
    3a. Regex literal versus division: a `/` that is not `/*` or `//` opens a regex literal only
       where a quote would open a string, so `a / b`, `n) / 2` and `5/month` are division or prose.
       The body honours `\\` escapes and `[...]` classes, where `/` does not close (`/[/{]/`,
       `/\\//`). Nothing in it counts: not a brace (`/\\{/.test(x)`), not a comment opener
       (`s.replace(/<!--/g, "")`). A regex must close on its line; one that does not is read as
       division, and no later `/` on that line is tried as a regex again.
    3a'. A template literal is kept as a string, but it usually embeds CSS (styled-components,
       emotion) or markup (`innerHTML`), so the comments of that content are masked inside it: a
       `/* */` or `<!-- -->` that closes before the backtick, and a `//` at a line start. An
       opener that does not close inside it is text, and nothing in it ends the template early.
    3b. Script code versus JSX text: script mode counts open JSX elements. A `<name` opens one only
       where an expression can start, or after the `>` or `}` that ends a previous element, so
       `a <b`, `useState<string>()` and `Array<Item>` are code; in a `.ts` file no `<` opens one
       (`<HTMLInputElement>el` is a type assertion). A tag that is not self-closing and
       not void (`<br>`) enters JSX text, `</` leaves it. In code a `//` or `/*` is a comment
       wherever it stands (`foo(); // strip <!-- x`); in JSX text only at a line start.
    4. Every opening `<button>`/`<Button>` tag outside a comment is recorded in `buttons` with its
       `{...}` expressions read at any depth. Markup inside a JS string in text, and JSX inside an
       attribute expression, is read for buttons too, each ending at its first `>` (flat), except
       inside a comment: an HTML comment in that string, a JS comment in that expression.
    5. Linear time: each character is read once, and a run with nothing to act on is copied whole.
       A tag that meets a `<` before its `>` ends there and that `<` is read next, so nothing is
       rescanned. A quote, JS string or `{` in a tag that never closes drops the tag, and the rest
       of the file is read again as text with tag reading off, at most once. A `<style>` or
       `<script>` searches for its closing tag once; in script mode a missing one is remembered, so
       `"<style>" * n` is not rescanned from each opener.
    6. A `<style>` body is masked by `mask_css_comments` in the dialect of its `lang` attribute
       before anything else reads it, so `.x { color: red; /* <!-- */ }` opens no HTML comment. A
       `<style>` inside an HTML comment is part of that comment.

    Known limits: JSX nested in an attribute expression is not lexed as JSX. The apostrophe in
    `render={() => <p>Don't</p>}` opens a JS string that runs to the end of its line, and a button
    there (`footer={<button>OK</button>}`) is read flat: it ends at its first `>`, so one with an
    arrow handler of its own, `footer={<button onClick={() => x}>OK</button>}`, loses its label. A
    generic arrow written `<T>(x: T) => x` in a `.tsx` file reads as a JSX element, so later mid-line comments in
    that file are read as JSX text (line-start ones are still masked). A `{...}` child of a JSX
    element is read as JSX text, not as code.
    """
    return MarkupMasker(content, mode).run()


def button_labels(content: str, mode: str = SCRIPT) -> list[str]:
    """The text label of every opening <button>/<Button> tag outside a comment, in file order."""
    masker = MarkupMasker(content, mode)
    masked = masker.run()
    labels = []
    for _, end in masker.buttons:
        match = BUTTON_LABEL_RE.match(masked, end)
        if match:
            labels.append(clean_text(match.group(1)))
    return labels


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    lines = read_lines(path)
    file_suffix = path.suffix.lower()
    content = "\n".join(lines)
    # Every pass reads a comment-masked copy with the source's offsets, so commented-out markup or CSS
    # never becomes a finding: markup and scripts through MarkupMasker in the dialect of the suffix
    # (which hands <style> and <script> bodies to their own dialect), style sheets through the CSS
    # comment masker in theirs. The masker alone decides what is a comment: no line is skipped for
    # its shape (`* { ... }` is a universal selector, not a comment continuation).
    markup = file_suffix in MARKUP_OR_SCRIPT
    masker = (
        MarkupMasker(content, SCRIPT if file_suffix in SCRIPT_SUFFIXES else MARKUP, jsx=file_suffix not in NO_JSX_SUFFIXES)
        if markup
        else None
    )
    masked = masker.run() if masker else mask_css_comments(content, STYLE_DIALECTS.get(file_suffix, CSS))
    masked_lines = masked.split("\n")
    newlines = [i for i, char in enumerate(content) if char == "\n"]

    def line_of(offset: int) -> int:
        return bisect.bisect_left(newlines, offset) + 1

    for number, raw_line in enumerate(lines, 1):
        # A line is read without its comments: a closed leading comment, `/* disabled */ <button>`,
        # hides nothing after it. A line with no code left is skipped.
        line = masked_lines[number - 1]
        if not line.strip():
            continue

        # visual-01: colored/thick left-border accent.
        if CSS_ACCENT_RE.search(line):
            record(findings, seen, "visual-01", path, number, line_evidence(raw_line))
        elif TAILWIND_ACCENT_RE.search(line) and TAILWIND_COLOR_RE.search(line):
            record(findings, seen, "visual-01", path, number, line_evidence(raw_line))

        # visual-02: decorative gradients/glows.
        if GRADIENT_RE.search(line):
            lowered = line.lower()
            if not ("mask" in lowered and "background" not in lowered):
                record(findings, seen, "visual-02", path, number, line_evidence(raw_line))

        # visual-03: pulsing/looping fake-live indicators.
        if PULSE_RE.search(line):
            record(findings, seen, "visual-03", path, number, line_evidence(raw_line))

        # behavior-07: fade-in/entrance animation patterns.
        if FADE_RE.search(line):
            record(findings, seen, "behavior-07", path, number, line_evidence(raw_line))

        # visual-05: sparkle icon references.
        if SPARKLE_RE.search(line):
            record(findings, seen, "visual-05", path, number, line_evidence(raw_line))

        # visual-11: decorative grid backgrounds.
        if GRID_BG_RE.search(line):
            record(findings, seen, "visual-11", path, number, line_evidence(raw_line))

        # behavior-09: hidden scrollbars.
        if HIDE_SCROLLBAR_RE.search(line):
            record(findings, seen, "behavior-09", path, number, line_evidence(raw_line))

        # copy-07: tiny tracked uppercase labels (Tailwind / CSS-in-JS).
        if tiny_caps(line):
            record(findings, seen, "copy-07", path, number, line_evidence(raw_line))

        # copy-*: only inspect display-like fragments.
        if markup:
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

    for selector_start, opened, closed in css_blocks(masked):
        declarations = masked[opened + 1 : closed]
        # copy-07: CSS block with uppercase + letter-spacing (a styled eyebrow). The selector is the
        # last 120 characters before the brace, as far back as the previous block.
        if UPPERCASE_DECL_RE.search(declarations) and LETTER_SPACING_DECL_RE.search(declarations):
            raw_selector = masked[max(selector_start, opened - 120) : opened]
            selector = clean_text(raw_selector)
            if raw_selector and not selector.startswith("@"):
                # Count lines from the selector's first character, not the blank lines before it.
                line_no = line_of(opened - len(raw_selector.lstrip()))
                record(
                    findings,
                    seen,
                    "copy-07",
                    path,
                    line_no,
                    f"{selector} {{ {truncate(declarations, 120)} }}",
                )
        # behavior-09: CSS rule hiding webkit scrollbars.
        pseudo = SCROLLBAR_SELECTOR_RE.search(masked, selector_start, opened)
        if pseudo and SCROLLBAR_HIDDEN_RE.search(declarations):
            line_no = line_of(pseudo.start())
            record(findings, seen, "behavior-09", path, line_no, masked[pseudo.start() : closed + 1])

    # copy-05: a submit input's value, on one line or across several. The finding is on the tag's first line.
    for input_match in INPUT_TAG_RE.finditer(masked) if markup else []:
        attrs = {k.lower(): v for k, v in ATTR_RE.findall(input_match.group(0))}
        if attrs.get("type", "").lower() == "submit":
            label = clean_text(attrs.get("value", ""))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, line_of(input_match.start()), f'input value "{label}"')

    # copy-05: every opening <button>/<Button> tag, on one line or across several. The finding is on
    # the tag's first line.
    for start, end in masker.buttons if masker else []:
        tag = masked[start:end]
        text_match = BUTTON_LABEL_RE.match(masked, end)
        if text_match:
            label = clean_text(text_match.group(1))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, line_of(start), f'button label "{label}"')
        # Icon-only buttons have no text child, so the aria-label is read from the tag itself.
        for attr_match in ARIA_LABEL_RE.finditer(tag):
            label = clean_text(attr_match.group(1))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, line_of(start), f'aria-label "{label}"')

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
