#!/usr/bin/env python3
"""Advisory static scan for Jetpack Compose / Kotlin UI sources.

Finds high-confidence candidates for ui-design rules in .kt/.kts files. It does
not compile, render, or inspect semantics. Confirm in context and on a device.

Examples:
  python3 scripts/scan_compose_ui.py app/src/main/java
  python3 scripts/scan_compose_ui.py --json --only visual-05,copy-05 app/src
  python3 scripts/scan_compose_ui.py --strict app/src
"""

from __future__ import annotations

import re
from pathlib import Path

from _common import (
    CodeMasker,
    check_copy_patterns,
    clean_text,
    line_evidence,
    read_lines,
    record,
    run_scan,
    segments_in_quotes,
    v_button_match,
)

TOOL = "scan_compose_ui.py"
SUFFIXES = {".kt", ".kts"}
RULES = {
    "behavior-06",
    "copy-05",
    "copy-08",
    "copy-09",
    "copy-11",
    "copy-12",
    "copy-13",
    "copy-14",
    "visual-02",
    "visual-03",
    "visual-05",
}

COMMENT_RE = re.compile(r"^\s*(?://|/\*|\*)")
SPARKLE_RE = re.compile(
    r"\b(?:Icons\.[A-Za-z0-9_.]*?)?(?:AutoAwesome|Sparkles?)\b"
    r"|\bR\.drawable\.[a-z0-9_]*sparkle[a-z0-9_]*"
    r"|painterResource\s*\([^)]*sparkle",
    re.IGNORECASE,
)
GRADIENT_RE = re.compile(
    r"\b(?:Brush\.)?(?:horizontalGradient|verticalGradient|radialGradient|sweepGradient|linearGradient)\s*\("
    r"|\bBrush\.[A-Za-z0-9_]*Gradient\b",
)
PULSE_RE = re.compile(r"\brememberInfiniteTransition\s*\(|\binfiniteRepeatable\s*\(")
TOAST_RE = re.compile(r"\bToast\.makeText\s*\(")
# The literal may follow `Text(` or a named `text =` argument; resources stay out of this check.
TEXT_CALL_RE = re.compile(r"\bText\s*\(\s*(?:text\s*=\s*)?\"([^\"]+)\"")
CONTENT_DESC_RE = re.compile(r"\bcontentDescription\s*=\s*\"([^\"]+)\"")


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    masker = CodeMasker()

    for number, line in enumerate(read_lines(path), 1):
        # Comments and string contents are blanked for the candidate checks that read code.
        code = masker.mask(line)
        if not line.strip() or COMMENT_RE.match(line):
            continue

        if SPARKLE_RE.search(line):
            record(findings, seen, "visual-05", path, number, line_evidence(line))
        if GRADIENT_RE.search(line):
            record(findings, seen, "visual-02", path, number, line_evidence(line))
        if PULSE_RE.search(line):
            record(findings, seen, "visual-03", path, number, line_evidence(line))
        if TOAST_RE.search(line):
            record(findings, seen, "behavior-06", path, number, line_evidence(line))

        # copy-05: vague Text/contentDescription labels. Text("OK") is often a
        # button label in Compose, so report it as a candidate.
        for match in TEXT_CALL_RE.finditer(line):
            if not code.startswith("Text", match.start()):
                continue  # inside a comment or a string
            label = clean_text(match.group(1))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, number, f'Text("{label}")')
        for match in CONTENT_DESC_RE.finditer(line):
            if not code.startswith("contentDescription", match.start()):
                continue
            label = clean_text(match.group(1))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, number, f'contentDescription="{label}"')

        fragments = segments_in_quotes(line, '"')
        if '"""' in line:
            # Keep raw string contents as a simple fallback for single-line strings.
            for raw in re.findall(r'"""([\s\S]*?)"""', line):
                fragments.append(raw)
        for fragment in fragments:
            if not fragment.strip():
                continue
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

    return findings


def main() -> int:
    return run_scan(
        tool=TOOL,
        description=__doc__ or "Advisory Compose UI scanner",
        suffixes=SUFFIXES,
        scan_file=scan_file,
        implemented_rules=RULES,
    )


if __name__ == "__main__":
    raise SystemExit(main())
