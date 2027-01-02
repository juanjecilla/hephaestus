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

SPARKLE_RE = re.compile(
    r"(?:systemName|systemImage)\s*:\s*\"[^\"]*sparkles?[^\"]*\""
    r"|\b(?:UIImage|NSImage)\s*\(\s*systemName\s*:\s*\"[^\"]*sparkles?[^\"]*\""
    r"|\bImage\s*\(\s*\"[^\"]*sparkles?[^\"]*\"",
    re.IGNORECASE,
)
# An argument list is read at most 256 characters past its `(`: an unbounded `[^)]*` rescanned the
# rest of the line from every `.shadow(` or `.symbolEffect(` in it.
GRADIENT_RE = re.compile(
    r"\b(?:LinearGradient|RadialGradient|AngularGradient|MeshGradient)\s*\("
    r"|\.shadow\s*\([^)]{0,256}\bcolor\s*:",
)
PULSE_RE = re.compile(
    r"\.symbolEffect\s*\([^)]{0,256}\.pulse\b|\.symbolEffect\s*\([^)]{0,256}options\s*:\s*\.repeating"
    r"|\brepeatForever\s*\(",
)
# Matched on the whole file, so the title may start on a later line than the call (`Button(\n"OK")`);
# the literal itself is one line, as a Swift string is.
BUTTON_TEXT_RE = re.compile(r"\bButton\s*\(\s*\"([^\"\n]+)\"")
TEXT_CALL_RE = re.compile(r"\bText\s*\(\s*\"([^\"\n]+)\"")
# Tokens the label tracker walks. Strings and comments are blanked before this runs. `action:` and
# `intent:` are read so `Button(action: save) { ... }` knows its trailing closure is the label.
LABEL_TOKEN_RE = re.compile(r"[{}()]|\b(?:Button|Label|Text)\b|\b(?:action|intent)(?=\s*:)")
# What may follow a Button/Label token: its argument list or its trailing closure, on any later line.
LABEL_OPEN_RE = re.compile(r"\s*([({])")
# `} label: {`: the action closure of a Button is followed by its label closure, possibly on the next line.
LABEL_ARG_RE = re.compile(r"\s*label\s*:\s*(?=\{)")
# The trailing closure of `Button(...) {`: the next code after the `)`, which may be on a later line.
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
    """Finds the Text views that are the label of a Button or Label, reading the whole masked file.

    Which closure is the label depends on what follows it, possibly on a later line, so the tracker
    walks the file as one text and looks ahead across newlines:

    - `Button { action } label: { label }` and `Button(role: r) { action } label: { label }`: the
      first trailing closure is the action, and only the closure after `label:` is the label.
    - `Button(action: save) { label }` (or `intent:`): the arguments already hold the action, so the
      trailing closure is the label. `Button("Title") { action }` has no label closure.
    - `Button(action: { ... }, label: { label })`, `Label(title: { label }, icon: { ... })`: the
      closure after `label:` or `title:` in the argument list.
    - `Label { title } icon: { ... }`: the first trailing closure is the title.

    A closure opens at the brace depth of its Button/Label token and closes when the depth falls
    back to it, so a sibling Text after the Button is never a label. Fed masked code, so braces in
    comments and strings do not count.
    """

    def __init__(self) -> None:
        self.depth = 0
        self.label_base: int | None = None
        self.action_base: int | None = None
        self.pending: dict | None = None

    def feed(self, code: str) -> list[int]:
        """Walk the masked file. Returns the offsets of Text tokens that are inside a label."""
        text_offsets: list[int] = []
        for match in LABEL_TOKEN_RE.finditer(code):
            token = match.group(0)
            pending = self.pending
            if pending and pending["state"] in ("trailing", "label_arg") and token != "{":
                # The closure that was expected did not come: nothing here is a label.
                self.pending = pending = None

            if token in ("Button", "Label"):
                if self.label_base is None and self.action_base is None and pending is None:
                    opener = LABEL_OPEN_RE.match(code, match.end())
                    if opener:
                        self.pending = {
                            "kind": token,
                            "base": self.depth,
                            "state": "trailing" if opener.group(1) == "{" else "call",
                            "parens": 0,
                            "action_arg": False,
                        }
            elif token == "Text":
                if self.label_base is not None:
                    text_offsets.append(match.start())
            elif token in ("action", "intent"):
                if pending and pending["state"] == "in_call" and pending["parens"] == 1 and self.depth == pending["base"]:
                    pending["action_arg"] = True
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
                            pending["state"] = "trailing"
                        else:
                            self.pending = pending = None
            elif token == "{":
                if pending and pending["state"] == "trailing":
                    if self.depth == pending["base"]:
                        if pending["kind"] == "Label" or pending["action_arg"]:
                            self.label_base = pending["base"]
                        else:
                            self.action_base = pending["base"]
                    self.pending = None
                elif pending and pending["state"] == "label_arg":
                    if self.depth == pending["base"]:
                        self.label_base = pending["base"]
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
                    self.label_base = pending["base"]
                    self.pending = None
                self.depth += 1
            elif token == "}":
                self.depth -= 1
                if self.label_base is not None and self.depth <= self.label_base:
                    self.label_base = None
                elif self.action_base is not None and self.depth <= self.action_base:
                    base, self.action_base = self.action_base, None
                    if LABEL_ARG_RE.match(code, match.end()):
                        # `} label: {`, on this line or a later one: the next closure is the label.
                        self.pending = {"state": "label_arg", "base": base}
        return text_offsets


def scan_file(path: Path) -> list[dict]:
    findings: list[dict] = []
    seen: set[tuple] = set()
    masker = CodeMasker("swift")
    lines = read_lines(path)
    # Every line is masked in order, comment lines included, so a block comment's state carries on.
    codes: list[str] = []
    texts: list[str] = []
    for line in lines:
        codes.append(masker.mask(line))
        texts.append(masker.uncommented)

    # Label closures may open and close on other lines than their Button, so they are found on the
    # whole masked file and mapped back to lines. Masking keeps every line's length.
    starts: list[int] = []
    offset = 0
    for code in codes:
        starts.append(offset)
        offset += len(code) + 1
    source = "\n".join(lines)
    whole_code = "\n".join(codes)
    labels: dict[int, list[str]] = {}

    def add_label(position: int, evidence: str) -> None:
        labels.setdefault(bisect.bisect_right(starts, position) - 1, []).append(evidence)

    # copy-05: a vague Button title, and the Text that is the label of a Button or Label. The call
    # and its literal may be on different lines; the finding is on the call's line. A Button counts
    # only where its name is live code, not in a comment or a string.
    for match in BUTTON_TEXT_RE.finditer(source):
        if whole_code.startswith("Button", match.start()):
            label = clean_text(match.group(1))
            if v_button_match(label):
                add_label(match.start(), f'Button("{label}")')
    for position in LabelTracker().feed(whole_code):
        match = TEXT_CALL_RE.match(source, position)
        if match:
            label = clean_text(match.group(1))
            if v_button_match(label):
                add_label(position, f'Text("{label}")')

    for index, line in enumerate(lines):
        number = index + 1
        code, text = codes[index], texts[index]
        # Nothing but blanks and comments: no candidate. `/* disabled */ Button("OK") {}` is read.
        if not text.strip():
            continue

        # A pattern counts only where it starts in live code, never inside a comment or a string.
        if live_search(SPARKLE_RE, line, code):
            record(findings, seen, "visual-05", path, number, line_evidence(line))
        if live_search(GRADIENT_RE, line, code):
            record(findings, seen, "visual-02", path, number, line_evidence(line))
        if live_search(PULSE_RE, line, code):
            record(findings, seen, "visual-03", path, number, line_evidence(line))

        for evidence in labels.get(index, []):
            record(findings, seen, "copy-05", path, number, evidence)

        fragments = segments_in_quotes(text, '"')
        if '"""' in text:
            fragments.extend(re.findall(r'"""([\s\S]*?)"""', text))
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
