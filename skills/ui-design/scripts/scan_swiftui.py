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
TEXT_CALL_RE = re.compile(r"\bText\s*\(\s*\"([^\"]+)\"")
# Tokens the label tracker walks. Strings and comments are blanked before this runs.
LABEL_TOKEN_RE = re.compile(r"[{}()]|\b(?:Button|Label|Text)\b")
# What may follow a Button/Label token: its argument list or its trailing closure.
LABEL_OPEN_RE = re.compile(r"\s*([({])")
# `} label: {`: the action closure of a Button is followed by its label closure.
LABEL_ARG_RE = re.compile(r"\s*label\s*:")
# The trailing closure of `Button(...) {`: it must follow the `)` on the same line.
TRAILING_BRACE_RE = re.compile(r"\s*\{")
# A named label closure inside the argument list: `Button(action: { ... }, label: { ... })` or
# `Label(title: { ... }, icon: { ... })`. The brace must directly follow the parameter name.
LABEL_PARAMS = {"label", "title"}


def follows_label_param(code: str, end: int) -> bool:
    """Whether `code[:end]` ends in `label:` or `title:`, read backwards without copying the prefix.

    The walk covers only the whitespace, the `:` and the name just before `end`, so checking every
    argument brace of a long line stays linear.
    """
    i = end
    while i > 0 and code[i - 1].isspace():
        i -= 1
    if i == 0 or code[i - 1] != ":":
        return False
    i -= 1
    while i > 0 and code[i - 1].isspace():
        i -= 1
    name_end = i
    while i > 0 and (code[i - 1].isalnum() or code[i - 1] == "_"):
        i -= 1
    return code[i:name_end] in LABEL_PARAMS


class LabelTracker:
    """Follows the label of each Button/Label through the braces, token by token.

    A label opens at the brace depth of its Button/Label token, not the depth of the line it
    starts on, and closes when the depth falls back to that level. A `{ ... } label: { ... }`
    pair keeps the label open across the action closure. Fed masked code, so braces in
    comments and strings do not count.
    """

    def __init__(self) -> None:
        self.depth = 0
        self.base: int | None = None
        self.pending: dict | None = None

    def feed(self, code: str) -> list[int]:
        """Walk one masked line. Returns the offsets of Text tokens that are inside a label."""
        text_offsets: list[int] = []
        for match in LABEL_TOKEN_RE.finditer(code):
            token = match.group(0)
            pending = self.pending
            if pending and pending["state"] == "after_call" and token != "{":
                # Something other than a trailing closure follows `Label(...)`: not a label block.
                self.pending = pending = None

            if token in ("Button", "Label"):
                if self.base is None and pending is None:
                    opener = LABEL_OPEN_RE.match(code, match.end())
                    if opener:
                        state = "brace" if opener.group(1) == "{" else "call"
                        self.pending = {"base": self.depth, "state": state, "parens": 0}
            elif token == "Text":
                if self.base is not None:
                    text_offsets.append(match.start())
            elif token == "(":
                if pending and pending["state"] == "call":
                    pending.update(state="in_call", parens=1)
                elif pending and pending["state"] == "in_call":
                    pending["parens"] += 1
            elif token == ")":
                if pending and pending["state"] == "in_call":
                    pending["parens"] -= 1
                    if pending["parens"] == 0:
                        if TRAILING_BRACE_RE.match(code, match.end()):
                            pending["state"] = "after_call"
                        else:
                            self.pending = pending = None
            elif token == "{":
                if pending and pending["state"] == "brace":
                    self.base = pending["base"]
                    self.pending = None
                elif pending and pending["state"] == "after_call":
                    if self.depth == pending["base"]:
                        self.base = pending["base"]
                    self.pending = None
                elif (
                    pending
                    and pending["state"] == "in_call"
                    and pending["parens"] == 1
                    # Only a brace at the call's own argument level can open an argument's closure;
                    # a brace inside the action closure is never a label, so its name is not read.
                    and self.depth == pending["base"]
                    and follows_label_param(code, match.start())
                ):
                    # A named label closure in the argument list: the label is open from here.
                    self.base = pending["base"]
                    self.pending = None
                self.depth += 1
            elif token == "}":
                self.depth -= 1
                if (
                    self.base is not None
                    and self.depth <= self.base
                    and LABEL_ARG_RE.match(code, match.end()) is None
                ):
                    self.base = None
        return text_offsets


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    masker = CodeMasker()
    tracker = LabelTracker()

    for number, line in enumerate(read_lines(path), 1):
        # Every line is walked, comment lines included, so a block comment's state carries on.
        code = masker.mask(line)
        label_texts = tracker.feed(code)
        if not line.strip() or COMMENT_RE.match(line):
            continue

        if SPARKLE_RE.search(line):
            record(findings, seen, "visual-05", path, number, line_evidence(line))
        if GRADIENT_RE.search(line):
            record(findings, seen, "visual-02", path, number, line_evidence(line))
        if PULSE_RE.search(line):
            record(findings, seen, "visual-03", path, number, line_evidence(line))

        for match in BUTTON_TEXT_RE.finditer(line):
            if not code.startswith("Button", match.start()):
                continue  # inside a comment or a string
            label = clean_text(match.group(1))
            if v_button_match(label):
                record(findings, seen, "copy-05", path, number, f'Button("{label}")')

        # The label of a Button/Label: the Text source line is the finding's line.
        for offset in label_texts:
            match = TEXT_CALL_RE.match(line, offset)
            if match:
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
