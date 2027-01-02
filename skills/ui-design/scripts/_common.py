"""Shared helpers for the ui-design static scanners (stdlib only)."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

EXCLUDE_DIRS = {
    ".git",
    ".hg",
    ".svn",
    ".next",
    ".nuxt",
    ".output",
    ".build",
    ".venv",
    "venv",
    "node_modules",
    "vendor",
    "dist",
    "build",
    "coverage",
    "Pods",
    "DerivedData",
    "__pycache__",
}

RULE_ID_RE = re.compile(r"^(?:copy|visual|hierarchy|layout|behavior|consistency|process)-\d{2}$")

VAGUE_BUTTONS = {"submit", "ok", "okay", "confirm", "go", "proceed"}

# A number such as `10,000` is read from its first digit (`(?<!\d[,.])` stops a match from starting
# again after each separator) and for at most 32 characters: an unbounded `[\d,.]*` rescanned the rest
# of a long `1,1,1,...` or `1,,1,,...` run from every digit in it (quadratic: seconds at 8 KB).
# audit_browser.js carries the same expression; run_tests.py fails if the two drift apart.
STATS_RE = re.compile(
    r"\b(?:"
    r"(?<!\d[,.])\d[\d,.]{0,31}\+?\s*(?:happy\s+)?(?:customers|users|teams|businesses|companies|countries|reviews|ratings?)"
    r"|\d+(?:\.\d+)?x\s+(?:faster|better|more\s+productive|cheaper|higher|lower)"
    r"|(?:trusted|loved)\s+by\s+\d[\d,.]{0,31}\+?"
    r"|\d+(?:\.\d+)?\s*%\s+(?:faster|uptime|satisfaction|less\s+churn)"
    r"|(?<!\d[,.])\d[\d,.]{0,31}\+?\s+(?:five|5)[- ]star\s+reviews"
    r")\b",
    re.IGNORECASE,
)

HYPE_RE = re.compile(
    r"\b(?:"
    r"seamless(?:ly)?|supercharg(?:e|ed|ing)|elevat(?:e|ing)|effortless(?:ly)?"
    r"|cutting[- ]edge|unleash(?:ing)?|empower(?:ing)?|revolutioniz(?:e|ing)"
    r"|game[- ]chang(?:er|ing)|next[- ]level|transformative|state[- ]of[- ]the[- ]art"
    r"|ai[- ]powered"
    r")\b",
    re.IGNORECASE,
)

VAGUE_ERROR_RE = re.compile(
    r"\b(?:oops\b|something went wrong|an error occurred|an unexpected error"
    r"|unknown error|unexpected error)\b",
    re.IGNORECASE,
)

GREETING_RE = re.compile(
    r"\b(?:good morning|good afternoon|good evening|welcome back"
    r"|hello,?\s+(?:there|again|friend))\b",
    re.IGNORECASE,
)

SEPARATOR_CHAR_RE = re.compile(r"[·•¶§]")
BAR_SEPARATOR_RE = re.compile(r"(?<=[A-Za-z0-9])\s*\|\s*(?=[A-Za-z0-9])")

ZERO_PAD_RE = re.compile(r"^0[1-9]$")


def clean_text(value: str) -> str:
    return re.sub(r"\s+", " ", value or "").strip()


def truncate(value: str, limit: int = 180) -> str:
    value = clean_text(value)
    return value if len(value) <= limit else value[: limit - 1] + "…"


def line_evidence(line: str) -> str:
    return truncate(line.strip())


def _walk_pruned(root: Path) -> list[Path]:
    """Every file below `root`, sorted as `sorted(root.rglob("*"))` would sort them.

    An excluded directory (`node_modules`, `build`, a dot directory...) is pruned before it is
    entered, so its files are never listed, stat'ed or sorted. Symlinked directories are not
    followed, as `rglob` does not follow them.
    """
    found: list[Path] = []
    for current, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in EXCLUDE_DIRS and not d.startswith(".")]
        base = Path(current)
        found.extend(base / name for name in filenames)
    return sorted(found)


def iter_files(paths: list[str], suffixes: set[str]):
    """Yield existing files deterministically, skipping common generated dirs."""
    seen: set[Path] = set()
    for raw in paths:
        root = Path(raw)
        if not root.exists():
            raise FileNotFoundError(raw)
        explicit_file = root.is_file()
        candidates = [root] if explicit_file else _walk_pruned(root)
        for path in candidates:
            if not path.is_file():
                continue
            if path.suffix.lower() not in suffixes:
                continue
            # Exclusions apply to directory scans only, and only to the parts below the
            # scanned root. A file the caller named is scanned whatever its parents are
            # called (`../build/.hidden/x.html` is still what they asked for).
            if not explicit_file:
                rel_parts = path.relative_to(root).parts
                if any(part in EXCLUDE_DIRS or part.startswith(".") for part in rel_parts[:-1]):
                    continue
            resolved = path.resolve()
            if resolved in seen:
                continue
            seen.add(resolved)
            yield path


class UnreadableFileError(OSError):
    """A scan target exists but cannot be read; it must not count as scanned."""


def read_lines(path: Path) -> list[str]:
    try:
        return path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError as exc:
        raise UnreadableFileError(f"{path}: {exc.strerror or exc}") from exc


def record(
    findings: list[dict],
    seen: set[tuple],
    rule: str,
    path: Path,
    line: int,
    evidence: str,
) -> None:
    ev = truncate(evidence)
    key = (rule, str(path), line, ev)
    if key in seen:
        return
    seen.add(key)
    findings.append({"rule": rule, "path": str(path), "line": line, "evidence": ev})


def segments_in_quotes(line: str, quotes: str = "\"'`") -> list[str]:
    r"""Return simple single-line quoted string contents, left to right, in one pass.

    A string opens at any quote in `quotes` and runs to the same quote; a backslash escapes the
    character after it (`\"` does not close), and a backslash at the end of the text closes nothing.
    A quote with no partner opens nothing and the scan goes on from the character after it.

    `line` is one line, as every caller passes. Linear: once a quote character `c` has no partner
    from one position, no later `c` has one either (a later `c` the failed scan passed over was
    escaped, and from just after it the scan is the same one), so `c` is not tried again. Each character is read at most once per quote character, where
    a regex search restarted at every later escaped quote and rescanned the rest of the line.
    """
    out: list[str] = []
    dead: set[str] = set()
    n = len(line)
    i = 0
    while i < n:
        quote = line[i]
        if quote not in quotes or quote in dead:
            i += 1
            continue
        j = i + 1
        while j < n and line[j] != quote:
            if line[j] == "\\":
                if j + 1 >= n or line[j + 1] == "\n":
                    break  # an escape with nothing after it: the string cannot close here
                j += 2
            else:
                j += 1
        if j < n and line[j] == quote:
            out.append(line[i + 1 : j])
            i = j + 1
        else:
            dead.add(quote)
            i += 1
    return out


def check_copy_patterns(
    line: str,
    rule: str,
    path: Path,
    lineno: int,
    findings: list[dict],
    seen: set[tuple],
    *,
    text: str | None = None,
    include_separators: bool = True,
    include_zero_pad: bool = False,
) -> None:
    """Record copy-* candidates from display-like text."""
    content = text if text is not None else line
    if rule == "copy-08":
        if not include_separators:
            return
        if SEPARATOR_CHAR_RE.search(content) or BAR_SEPARATOR_RE.search(content):
            # Avoid matching TypeScript union annotations (e.g. `string | number`).
            if BAR_SEPARATOR_RE.search(content) and not SEPARATOR_CHAR_RE.search(content):
                stripped = content.strip()
                if re.search(r":\s*[A-Za-z_][\w<>\[\].]*\s*\|", content):
                    return
                if stripped.startswith(("type ", "interface ", "import ", "export ")):
                    return
            record(findings, seen, rule, path, lineno, content)
        return
    if rule == "copy-09":
        if not include_zero_pad:
            return
        if ZERO_PAD_RE.match(content.strip()):
            record(findings, seen, rule, path, lineno, content)
        return
    if rule == "copy-11":
        match = STATS_RE.search(content)
        if match:
            record(findings, seen, rule, path, lineno, match.group(0))
    elif rule == "copy-12":
        match = HYPE_RE.search(content)
        if match:
            record(findings, seen, rule, path, lineno, match.group(0))
    elif rule == "copy-13":
        match = VAGUE_ERROR_RE.search(content)
        if match:
            record(findings, seen, rule, path, lineno, match.group(0))
    elif rule == "copy-14":
        match = GREETING_RE.search(content)
        if match:
            record(findings, seen, rule, path, lineno, match.group(0))


def v_button_match(text: str) -> bool:
    return clean_text(text).strip(".!:;").lower() in VAGUE_BUTTONS


def build_parser(description: str, implemented_rules: set[str], epilog: str | None = None):
    parser = argparse.ArgumentParser(description=description, epilog=epilog)
    parser.add_argument("paths", nargs="+", help="files or directories to scan")
    parser.add_argument("--json", action="store_true", help="emit machine-readable JSON")
    parser.add_argument(
        "--only",
        action="append",
        default=[],
        metavar="RULE[,RULE]",
        help="limit to canonical rule IDs (repeatable or comma-separated)",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="exit 1 when candidates remain after filtering (advisory stays default)",
    )
    return parser


def parse_only(values: list[str], implemented_rules: set[str]) -> set[str]:
    requested: set[str] = set()
    for value in values:
        for part in value.split(","):
            rule = part.strip()
            if not rule:
                continue
            if not RULE_ID_RE.match(rule) or rule not in implemented_rules:
                raise ValueError(
                    f"unknown or unimplemented rule for this scanner: {rule!r}. "
                    f"Implemented: {', '.join(sorted(implemented_rules))}"
                )
            requested.add(rule)
    return requested


def run_scan(
    *,
    tool: str,
    description: str,
    suffixes: set[str],
    scan_file,
    implemented_rules: set[str],
) -> int:
    parser = build_parser(description, implemented_rules)
    args = parser.parse_args()
    try:
        only = parse_only(args.only, implemented_rules)
    except ValueError as exc:
        parser.error(str(exc))
    try:
        files = list(iter_files(args.paths, suffixes))
    except FileNotFoundError as exc:
        print(f"{tool}: path not found: {exc}", file=sys.stderr)
        return 2

    findings: list[dict] = []
    for path in files:
        try:
            found = scan_file(path)
        except UnreadableFileError as exc:
            print(f"{tool}: cannot read {exc}", file=sys.stderr)
            return 2
        if only:
            found = [f for f in found if f["rule"] in only]
        findings.extend(found)

    counts: dict[str, int] = {}
    for f in findings:
        counts[f["rule"]] = counts.get(f["rule"], 0) + 1

    if args.json:
        payload = {
            "tool": tool,
            "paths": args.paths,
            "filesScanned": len(files),
            "implementedRules": sorted(implemented_rules),
            "only": sorted(only) if only else None,
            "strict": args.strict,
            "summary": {"total": len(findings), "byRule": dict(sorted(counts.items()))},
            "findings": findings,
        }
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        for f in findings:
            print(f"{f['path']}:{f['line']}: [{f['rule']}] {f['evidence']}")
        if findings:
            detail = ", ".join(f"{rule}={count}" for rule, count in sorted(counts.items()))
            print(f"\n{len(findings)} candidate(s) in {len(files)} file(s): {detail}")
            print("Advisory candidates only. Confirm against the rendered UI and project rules.")
        else:
            print(f"No candidates in {len(files)} file(s). This is not a pass; agent review still applies.")

    if args.strict and findings:
        return 1
    return 0


BLOCK_COMMENT_TOKEN_RE = re.compile(r"/\*|\*/")


class CodeMasker:
    r"""Blanks comments and string contents to spaces, keeping every line the same length.

    Shared by the Kotlin (`language="kotlin"`) and Swift (`language="swift"`) scanners. A block
    comment or a multi-line string carries over to the following lines, so the masker is fed each
    line of a file in order. It keeps a stack of contexts; the top one decides what a character is:

    ===================  ==============================================  ===========================
    Context              Opens                                           Ends
    ===================  ==============================================  ===========================
    code                 (the file)                                      (the file)
    block comment        `/*` in code or interpolation                   the `*/` that matches it:
                                                                         `/* a /* b */ c */` is one
                                                                         comment (both languages nest)
    string `"..."`       `"` in code or interpolation                    its closing `"`, or the end of
                                                                         the line (then everything
                                                                         opened inside it closes too)
    raw string           three `"` in code or interpolation              the next run of three or more
                                                                         `"`
    interpolation        Kotlin `${` (brace depth) or Swift `\(`         the `}` or `)` that matches it
                         (paren depth), inside either string
    char literal         `'` in code or interpolation                    its closing `'` on that line
    line comment         `//` in code or interpolation                   the end of the line
    ===================  ==============================================  ===========================

    Invariants:

    1. Each output line has its input line's length, so a column in the masked copy is a column
       in the source.
    2. Everything but code is blanked, interpolation included: it sits inside a string.
    3. Nothing inside a comment is lexed except the comment delimiters, and nothing inside a
       string changes the file's comment state: `"${format("/*")}"` and `"\(format("/*"))"` are
       strings from the first quote to the last, and `/* a /* b */ Text("x") */` is one comment.
    4. Escapes are read before interpolation: Kotlin's `\$` and Swift's `\\(` stay literal.
       Kotlin raw strings have no escapes; Swift multi-line strings do. Swift's `${` and Kotlin's
       `\(` are plain text.
    5. Linear time: each character is visited once.

    Known limits: Swift extended delimiters (`#"..."#`) are read as ordinary strings, and Swift's
    bare regex literals (`/[a-z]+/`) as code, so a quote or comment opener inside one is lexed.
    """

    def __init__(self, language: str = "kotlin") -> None:
        if language not in ("kotlin", "swift"):
            raise ValueError(f"unknown language {language!r}")
        self.swift = language == "swift"
        # Frames: ["block", depth], ["str"], ["raw"], ["interp", depth].
        self.stack: list[list] = []
        # The last line fed, with only its comments blanked (strings kept): what the copy checks read.
        self.uncommented = ""
        self._line = ""
        self._code: list[str] = []
        self._kept: list[str] = []

    def mask(self, line: str) -> str:
        """Mask one line; also sets `uncommented` for it."""
        self._line, self._code, self._kept = line, [], []
        i = 0
        n = len(line)
        stack = self.stack
        while i < n:
            top = stack[-1][0] if stack else "code"
            if top == "block":
                token = BLOCK_COMMENT_TOKEN_RE.search(line, i)
                if token is None:
                    i = self._emit(i, n, "comment")
                    break
                stack[-1][1] += 1 if token.group(0) == "/*" else -1
                if stack[-1][1] == 0:
                    stack.pop()
                i = self._emit(i, token.end(), "comment")
            elif top in ("str", "raw"):
                i = self._string(line, i)
            else:
                i = self._code_char(line, i, interp=top == "interp")
        # A one-line string cannot pass the end of its line, nor can anything opened inside it.
        for index, frame in enumerate(stack):
            if frame[0] == "str":
                del stack[index:]
                break
        self.uncommented = "".join(self._kept)
        return "".join(self._code)

    def _emit(self, start: int, end: int, kind: str) -> int:
        """Append `line[start:end]`: code is kept in both copies, a string only in `uncommented`."""
        text = self._line[start:end]
        blank = " " * (end - start)
        self._code.append(text if kind == "code" else blank)
        self._kept.append(blank if kind == "comment" else text)
        return end

    def _opens_interpolation(self, line: str, i: int) -> bool:
        return line.startswith("\\(" if self.swift else "${", i)

    def _string(self, line: str, i: int) -> int:
        stack = self.stack
        raw = stack[-1][0] == "raw"
        if self._opens_interpolation(line, i):
            stack.append(["interp", 1])
            return self._emit(i, i + 2, "string")
        char = line[i]
        if char == "\\" and (self.swift or not raw):
            return self._emit(i, min(i + 2, len(line)), "string")
        if raw and line.startswith('"' * 3, i):
            j = i + 3
            while j < len(line) and line[j] == '"':
                j += 1
            stack.pop()
            return self._emit(i, j, "string")
        if not raw and char == '"':
            stack.pop()
        return self._emit(i, i + 1, "string")

    def _code_char(self, line: str, i: int, *, interp: bool) -> int:
        stack = self.stack
        n = len(line)
        char = line[i]
        if line.startswith("//", i):
            return self._emit(i, n, "comment")
        if line.startswith("/*", i):
            stack.append(["block", 1])
            return self._emit(i, i + 2, "comment")
        if line.startswith('"' * 3, i):
            stack.append(["raw"])
            return self._emit(i, i + 3, "string")
        if char == '"':
            stack.append(["str"])
            return self._emit(i, i + 1, "string")
        if char == "'":
            # A Kotlin char literal such as '"' must not open a string.
            j = i + 1
            while j < n and line[j] != "'":
                j += 2 if line[j] == "\\" else 1
            return self._emit(i, min(j + 1, n), "string")
        if interp:
            opener, closer = ("(", ")") if self.swift else ("{", "}")
            if char == opener:
                stack[-1][1] += 1
            elif char == closer:
                stack[-1][1] -= 1
                if stack[-1][1] == 0:
                    stack.pop()
            return self._emit(i, i + 1, "string")
        return self._emit(i, i + 1, "code")


def live_search(pattern: re.Pattern, line: str, code: str) -> bool:
    """Whether `pattern` matches `line` at a position the masker left as code (not a comment or string)."""
    return any(not code[m.start()].isspace() for m in pattern.finditer(line))
