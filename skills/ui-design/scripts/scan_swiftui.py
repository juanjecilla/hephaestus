#!/usr/bin/env python3
"""Advisory static scan for SwiftUI / Swift UI sources.

Finds high-confidence candidates for ui-design rules in .swift files. It does
not compile, render, or replace VoiceOver/HIG review. Confirm every candidate.

Examples:
  python3 scripts/scan_swiftui.py App/
  python3 scripts/scan_swiftui.py --json --only visual-05,visual-02 App/
  python3 scripts/scan_swiftui.py --strict App/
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
    v_button_match,
)

TOOL = "scan_swiftui.py"
SUFFIXES = {".swift"}
RULES = {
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
    r"(?:systemName|systemImage)\s*:\s*\"[^\"]*sparkles?[^\"]*\""
    r"|\b(?:UIImage|NSImage)\s*\(\s*systemName\s*:\s*\"[^\"]*sparkles?[^\"]*\""
    r"|\bImage\s*\(\s*\"[^\"]*sparkles?[^\"]*\"",
    re.IGNORECASE,
)
GRADIENT_RE = re.compile(
    r"\b(?:LinearGradient|RadialGradient|AngularGradient|MeshGradient)\s*\("
    r"|\.shadow\s*\([^)]*\bcolor\s*:",
)
PULSE_RE = re.compile(
    r"\.symbolEffect\s*\([^)]*\.pulse\b|\.symbolEffect\s*\([^)]*options\s*:\s*\.repeating"
    r"|\brepeatForever\s*\(",
)
BUTTON_TEXT_RE = re.compile(r"\bButton\s*\(\s*\"([^\"]+)\"")
BUTTON_START_RE = re.compile(r"\b(?:Button|Label)\s*(?:\(|\{)")
TEXT_CALL_RE = re.compile(r"\bText\s*\(\s*\"([^\"]+)\"")
STRING_LITERAL_RE = re.compile(r'"(?:\\.|[^"\\])*"')


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    # SwiftUI closure buttons span lines: Button {\n save()\n} label: {\n Text("Submit")\n}.
    # A Button/Label opens a label block at the brace depth it starts on; the block ends
    # when the depth falls back to that level. Braces inside string literals do not count.
    depth = 0
    label_base: int | None = None

    for number, line in enumerate(read_lines(path), 1):
        if not line.strip() or COMMENT_RE.match(line):
            continue

        if SPARKLE_RE.search(line):
            record(findings, seen, "visual-05", path, number, line_evidence(line))
        if GRADIENT_RE.search(line):
            record(findings, seen, "visual-02", path, number, line_evidence(line))
        if PULSE_RE.search(line):
            record(findings, seen, "visual-03", path, number, line_evidence(line))

        for match in BUTTON_TEXT_RE.finditer(line):
            label = clean_text(match.group(1))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, number, f'Button("{label}")')

        code = STRING_LITERAL_RE.sub('""', line)
        starts_label = BUTTON_START_RE.search(code) is not None
        in_label = starts_label or label_base is not None
        depth_before = depth
        depth += code.count("{") - code.count("}")
        if starts_label and label_base is None:
            label_base = depth_before
        if label_base is not None and depth <= label_base:
            label_base = None

        # The label of a Button/Label: the Text source line is the finding's line.
        if in_label:
            for match in TEXT_CALL_RE.finditer(line):
                label = clean_text(match.group(1))
                if v_button_match(label):
                    record(findings, seen, "copy-05", path, number, f'Text("{label}")')

        fragments = segments_in_quotes(line, '"')
        if '"""' in line:
            fragments.extend(re.findall(r'"""([\s\S]*?)"""', line))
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
        description=__doc__ or "Advisory SwiftUI scanner",
        suffixes=SUFFIXES,
        scan_file=scan_file,
        implemented_rules=RULES,
    )


if __name__ == "__main__":
    raise SystemExit(main())
