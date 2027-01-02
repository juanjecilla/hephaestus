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

import bisect
import re
from pathlib import Path

from _common import (
    CodeMasker,
    check_copy_patterns,
    clean_text,
    line_evidence,
    live_search,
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

# Gaps are bounded or run only over characters the next token cannot start with, so a long run of
# `Icons.` or `painterResource(` is not rescanned from each occurrence. `Icons.Filled.AutoAwesome`
# still matches: the icon name is found on its own.
SPARKLE_RE = re.compile(
    r"\b(?:AutoAwesome|Sparkles?)\b"
    r"|\bR\.drawable\.[a-z0-9_]{0,128}sparkle"
    r"|painterResource\s*\([^)]{0,256}sparkle",
    re.IGNORECASE,
)
GRADIENT_RE = re.compile(
    r"\b(?:Brush\.)?(?:horizontalGradient|verticalGradient|radialGradient|sweepGradient|linearGradient)\s*\("
    r"|\bBrush\.[A-Za-z0-9_]*Gradient\b",
)
PULSE_RE = re.compile(r"\brememberInfiniteTransition\s*\(|\binfiniteRepeatable\s*\(")
TOAST_RE = re.compile(r"\bToast\.makeText\s*\(")
# The literal may follow `Text(` or a named `text =` argument; resources stay out of this check. Both
# are matched on the whole file, so the literal may start on a later line than the call (`Text(\n
# text = "Submit"\n)`); the literal itself is one line, as a Kotlin string is.
TEXT_CALL_RE = re.compile(r"\bText\s*\(\s*(?:text\s*=\s*)?\"([^\"\n]+)\"")
CONTENT_DESC_RE = re.compile(r"\bcontentDescription\s*=\s*\"([^\"\n]+)\"")


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    masker = CodeMasker("kotlin")
    lines = read_lines(path)
    # Every line is masked in order, so a block comment's state carries on. `code` blanks comments
    # and strings; `text` blanks comments only. Masking keeps each line's length, so an offset in
    # the joined copies is an offset in the joined source.
    codes: list[str] = []
    texts: list[str] = []
    for line in lines:
        codes.append(masker.mask(line))
        texts.append(masker.uncommented)
    source = "\n".join(lines)
    whole_code = "\n".join(codes)
    starts: list[int] = []
    offset = 0
    for line in lines:
        starts.append(offset)
        offset += len(line) + 1

    # copy-05: vague Text/contentDescription labels, the call and its literal on one line or several.
    # Text("OK") is often a button label in Compose, so report it as a candidate. A call counts only
    # where its name is live code (not in a comment or a string); the finding is on the name's line.
    labels: dict[int, list[str]] = {}
    for pattern, name, evidence in (
        (TEXT_CALL_RE, "Text", 'Text("{}")'),
        (CONTENT_DESC_RE, "contentDescription", 'contentDescription="{}"'),
    ):
        for match in pattern.finditer(source):
            if not whole_code.startswith(name, match.start()):
                continue
            label = clean_text(match.group(1))
            if v_button_match(label):
                index = bisect.bisect_right(starts, match.start()) - 1
                labels.setdefault(index, []).append(evidence.format(label))

    for index, line in enumerate(lines):
        number = index + 1
        code, text = codes[index], texts[index]
        # A line left empty by masking (blank, a comment, or inside a block comment) has nothing to
        # report, but a line whose comment closes before live code, `/* disabled */ Text("OK")`, is
        # read like any other.
        if not text.strip():
            continue

        # A pattern counts only where it starts in live code, never inside a comment or a string.
        if live_search(SPARKLE_RE, line, code):
            record(findings, seen, "visual-05", path, number, line_evidence(line))
        if live_search(GRADIENT_RE, line, code):
            record(findings, seen, "visual-02", path, number, line_evidence(line))
        if live_search(PULSE_RE, line, code):
            record(findings, seen, "visual-03", path, number, line_evidence(line))
        if live_search(TOAST_RE, line, code):
            record(findings, seen, "behavior-06", path, number, line_evidence(line))

        for evidence in labels.get(index, []):
            record(findings, seen, "copy-05", path, number, evidence)

        fragments = segments_in_quotes(text, '"')
        if '"""' in text:
            # Keep raw string contents as a simple fallback for single-line strings.
            for raw in re.findall(r'"""([\s\S]*?)"""', text):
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
