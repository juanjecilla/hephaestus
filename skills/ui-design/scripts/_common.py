"""Shared helpers for the ui-design static scanners (stdlib only)."""

from __future__ import annotations

import argparse
import json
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

STATS_RE = re.compile(
    r"\b(?:"
    r"\d[\d,.]*\+?\s*(?:happy\s+)?(?:customers|users|teams|businesses|companies|countries|reviews|ratings?)"
    r"|\d+(?:\.\d+)?x\s+(?:faster|better|more\s+productive|cheaper|higher|lower)"
    r"|(?:trusted|loved)\s+by\s+\d[\d,.]*\+?"
    r"|\d+(?:\.\d+)?\s*%\s+(?:faster|uptime|satisfaction|less\s+churn)"
    r"|\d[\d,.]*\+?\s+(?:five|5)[- ]star\s+reviews"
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


def iter_files(paths: list[str], suffixes: set[str]):
    """Yield existing files deterministically, skipping common generated dirs."""
    seen: set[Path] = set()
    for raw in paths:
        root = Path(raw)
        if not root.exists():
            raise FileNotFoundError(raw)
        explicit_file = root.is_file()
        candidates = [root] if explicit_file else sorted(root.rglob("*"))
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
    """Return simple single-line quoted string contents."""
    if not quotes:
        return []
    quote_class = re.escape(quotes)
    # Escaped pairs and ordinary characters are disjoint (an ordinary character
    # excludes the backslash), so each backslash has exactly one way to match.
    # With `.` in both branches, a long run of backslashes backtracks exponentially.
    pattern = re.compile(rf"([{quote_class}])((?:\\.|(?!\1)[^\\])*)\1")
    return [m.group(2) for m in pattern.finditer(line)]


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


class CodeMasker:
    """Blanks comments and string contents to spaces, keeping every line the same length.

    A block comment or a multi-line string carries over to the following lines, so the
    masker is fed each line of a file in order.
    """

    def __init__(self) -> None:
        self.in_block = False
        self.in_multiline = False

    def mask(self, line: str) -> str:
        out: list[str] = []
        i = 0
        n = len(line)
        while i < n:
            if self.in_block:
                end = line.find("*/", i)
                stop = n if end == -1 else end + 2
                self.in_block = end == -1
                out.append(" " * (stop - i))
                i = stop
            elif self.in_multiline:
                end = line.find('"""', i)
                stop = n if end == -1 else end + 3
                self.in_multiline = end == -1
                out.append(" " * (stop - i))
                i = stop
            elif line.startswith("//", i):
                out.append(" " * (n - i))
                break
            elif line.startswith("/*", i):
                self.in_block = True
                out.append("  ")
                i += 2
            elif line.startswith('"""', i):
                self.in_multiline = True
                out.append("   ")
                i += 3
            elif line[i] == "'":
                # A Kotlin char literal such as '"' must not open a string.
                j = i + 1
                while j < n and line[j] != "'":
                    j += 2 if line[j] == "\\" else 1
                stop = min(j + 1, n)
                out.append(" " * (stop - i))
                i = stop
            elif line[i] == '"':
                j = i + 1
                while j < n and line[j] != '"':
                    j += 2 if line[j] == "\\" else 1
                stop = min(j + 1, n)
                out.append(" " * (stop - i))
                i = stop
            else:
                out.append(line[i])
                i += 1
        return "".join(out)
