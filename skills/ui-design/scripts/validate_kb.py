#!/usr/bin/env python3
"""Validate the ui-design knowledge base and its script rule coverage.

Checks:
- canonical rule table shape, unique IDs, expected category counts, and source codes;
- all 50 video tips and 53 gwevans bullets are mapped once to existing rules;
- every mapped rule cites its source code, and every cited code is in a map;
- profile tip references exist;
- each script's implemented rule IDs exist and match the rules.md Check column;
- local Markdown links resolve;
- no video/image media was committed with the skill.

Exit 0 when valid, 1 with errors otherwise.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REFS = ROOT / "references"
SCRIPTS = ROOT / "scripts"
RULE_RE = re.compile(r"^(?:copy|visual|hierarchy|layout|behavior|consistency|process)-\d{2}$")
EXPECTED_COUNTS = {
    "copy": 14,
    "visual": 15,
    "hierarchy": 4,
    "layout": 13,
    "behavior": 10,
    "consistency": 5,
    "process": 7,
}
SCRIPT_FILES = {
    "scan_web.py": "scan_web",
    "scan_compose_ui.py": "scan_compose_ui",
    "scan_swiftui.py": "scan_swiftui",
    "audit_browser.js": "audit_browser",
}
MEDIA_SUFFIXES = {".mp4", ".mov", ".m4v", ".webm", ".mkv", ".avi", ".jpg", ".jpeg", ".png", ".gif", ".webp"}


def parse_rules(errors: list[str]) -> dict[str, dict[str, str]]:
    text = (REFS / "rules.md").read_text(encoding="utf-8")
    rules: dict[str, dict[str, str]] = {}
    for lineno, line in enumerate(text.splitlines(), 1):
        match = re.match(r"^\|\s*([a-z]+-\d{2})\s*\|", line)
        if not match:
            continue
        rule_id = match.group(1)
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 5:
            errors.append(f"rules.md:{lineno}: {rule_id} has {len(cells)} table cells, expected 5")
            continue
        if rule_id in rules:
            errors.append(f"rules.md:{lineno}: duplicate rule {rule_id}")
            continue
        rules[rule_id] = {
            "id": rule_id,
            "rule": cells[1],
            "exceptions": cells[2],
            "sources": cells[3],
            "check": cells[4],
        }
    for category, expected in EXPECTED_COUNTS.items():
        actual = sum(1 for rid in rules if rid.startswith(category + "-"))
        if actual != expected:
            errors.append(f"rules.md: category {category} has {actual} rules, expected {expected}")
    for rid, row in rules.items():
        if not RULE_RE.match(rid):
            errors.append(f"rules.md: invalid rule ID {rid}")
        for field in ("rule", "exceptions", "sources", "check"):
            if not row[field]:
                errors.append(f"rules.md: {rid} has an empty {field} column")
    return rules


def section(text: str, start_marker: str, end_marker: str | None = None) -> str:
    start = text.find(start_marker)
    if start == -1:
        return ""
    start += len(start_marker)
    end = text.find(end_marker, start) if end_marker else -1
    return text[start:end] if end != -1 else text[start:]


def parse_source_maps(errors: list[str], rules: dict[str, dict[str, str]]) -> tuple[set[str], set[str]]:
    text = (REFS / "sources.md").read_text(encoding="utf-8")
    video_section = section(text, "### gkurt videos", "### gwevans")
    gwevans_section = section(text, "### gwevans", "\n## ")
    if not video_section:
        errors.append("sources.md: missing gkurt videos source map")
    if not gwevans_section:
        errors.append("sources.md: missing gwevans source map")

    video_map: dict[str, str] = {}
    for line in video_section.splitlines():
        m = re.match(r"^\|\s*(S[1-5]-P[1-5]-\d{2})\s*\|", line)
        if not m:
            continue
        code = m.group(1)
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 3:
            errors.append(f"sources.md: malformed video map row for {code}")
            continue
        rule_ids = [r.strip() for r in cells[2].split(",") if r.strip()]
        if not rule_ids:
            errors.append(f"sources.md: {code} has no canonical-rule target")
        if code in video_map:
            errors.append(f"sources.md: duplicate video code {code}")
        video_map[code] = rule_ids
        pm = re.match(r"^S([1-5])-P([1-5])-(\d{2})$", code)
        if not pm or pm.group(1) != pm.group(2) or not (1 <= int(pm.group(3)) <= 10):
            errors.append(f"sources.md: invalid video source code {code}")
        for rid in rule_ids:
            if rid not in rules:
                errors.append(f"sources.md: {code} maps to unknown rule {rid}")
            elif code not in [s.strip() for s in rules[rid]["sources"].split(",")]:
                errors.append(f"rules.md: {rid} does not cite mapped source {code}")
    expected_video = {f"S{p}-P{p}-{tip:02d}" for p in range(1, 6) for tip in range(1, 11)}
    actual_video = set(video_map)
    if actual_video != expected_video:
        missing = sorted(expected_video - actual_video)
        extra = sorted(actual_video - expected_video)
        errors.append(f"sources.md: video map mismatch; missing={missing}, unexpected={extra}")

    gwevans_map: dict[str, str] = {}
    for line in gwevans_section.splitlines():
        m = re.match(r"^\|\s*(GW-\d{2})\s*\|", line)
        if not m:
            continue
        code = m.group(1)
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 3:
            errors.append(f"sources.md: malformed gwevans map row for {code}")
            continue
        rule_ids = [r.strip() for r in cells[2].split(",") if r.strip()]
        if not rule_ids:
            errors.append(f"sources.md: {code} has no canonical-rule target")
        if code in gwevans_map:
            errors.append(f"sources.md: duplicate gwevans code {code}")
        gwevans_map[code] = rule_ids
        for rid in rule_ids:
            if rid not in rules:
                errors.append(f"sources.md: {code} maps to unknown rule {rid}")
            elif code not in [s.strip() for s in rules[rid]["sources"].split(",")]:
                errors.append(f"rules.md: {rid} does not cite mapped source {code}")
    expected_gw = {f"GW-{i:02d}" for i in range(1, 54)}
    if set(gwevans_map) != expected_gw:
        missing = sorted(expected_gw - set(gwevans_map))
        extra = sorted(set(gwevans_map) - expected_gw)
        errors.append(f"sources.md: gwevans map mismatch; missing={missing}, unexpected={extra}")

    profile_text = (REFS / "profile-tips.md").read_text(encoding="utf-8")
    profile_ids = set(re.findall(r"^\|\s*(P\d{2})\s*\|", profile_text, re.M))
    expected_profile = {f"P{i:02d}" for i in range(1, 17)}
    if profile_ids != expected_profile:
        errors.append(
            f"profile-tips.md: expected P01..P16, got {sorted(profile_ids)} "
            f"(missing={sorted(expected_profile - profile_ids)})"
        )

    allowed_source_re = re.compile(r"^(?:S[1-5]-P[1-5]-\d{2}|GW-\d{2}|S9-P\d{2})$")
    for rid, row in rules.items():
        codes = [c.strip() for c in row["sources"].split(",") if c.strip()]
        if not codes:
            errors.append(f"rules.md: {rid} has no source citations")
        for code in codes:
            if not allowed_source_re.match(code):
                errors.append(f"rules.md: {rid} has malformed source code {code!r}")
                continue
            if code.startswith("S9-P"):
                pid = code.split("-")[1]
                if pid not in profile_ids:
                    errors.append(f"rules.md: {rid} cites unknown profile note {code}")
            elif code.startswith("S") and code not in video_map:
                errors.append(f"rules.md: {rid} cites unknown video code {code}")
            elif code.startswith("GW-") and code not in gwevans_map:
                errors.append(f"rules.md: {rid} cites unknown gwevans code {code}")

    return set(video_map), set(gwevans_map)


def parse_script_rules() -> dict[str, set[str]]:
    implemented: dict[str, set[str]] = {}
    for filename, short_name in SCRIPT_FILES.items():
        text = (SCRIPTS / filename).read_text(encoding="utf-8")
        if filename.endswith(".py"):
            block_match = re.search(r"RULES\s*=\s*\{(.*?)\}", text, re.S)
            block = block_match.group(1) if block_match else ""
        else:
            block_match = re.search(r"RULE_IDS\s*=\s*\[(.*?)\]", text, re.S)
            block = block_match.group(1) if block_match else ""
        rule_ids = set(re.findall(r"""["']((?:copy|visual|hierarchy|layout|behavior|consistency|process)-\d{2})["']""", block))
        implemented[short_name] = rule_ids
    return implemented


def check_script_coverage(errors: list[str], rules: dict[str, dict[str, str]]) -> None:
    implemented = parse_script_rules()
    for script_name, ids in implemented.items():
        for rid in sorted(ids):
            if rid not in rules:
                errors.append(f"{script_name}: implements unknown rule {rid}")
        for rid, row in rules.items():
            mentions = script_name in row["check"]
            is_implemented = rid in ids
            if mentions and not is_implemented:
                errors.append(f"rules.md: {rid} says {script_name} checks it, but {script_name} does not implement it")
            if is_implemented and not mentions:
                errors.append(f"rules.md: {rid} is implemented by {script_name} but its Check column does not mention it")
    # Every rule needs at least one check path.
    for rid, row in rules.items():
        if not row["check"].strip():
            errors.append(f"rules.md: {rid} has no check path")


def check_sources_metadata(errors: list[str]) -> None:
    text = (REFS / "sources.md").read_text(encoding="utf-8")
    for sid in [f"S{i}" for i in range(1, 11)]:
        if not re.search(rf"^\|\s*{sid}\s*\|", text, re.M):
            errors.append(f"sources.md: missing source register entry {sid}")
    for rid in [f"R{i}" for i in range(1, 13)]:
        if not re.search(rf"^\|\s*{rid}\s*\|", text, re.M):
            errors.append(f"sources.md: missing linked resource entry {rid}")
    required = [
        "50 tips",
        "53-bullet",
        "S1-P1-01",
        "GW-01",
        "GW-53",
        "Coverage notes",
        "Primary standards",
    ]
    for token in required:
        if token not in text:
            errors.append(f"sources.md: missing expected content {token!r}")


def check_skill_and_links(errors: list[str]) -> None:
    skill = ROOT / "SKILL.md"
    if not skill.exists():
        errors.append("SKILL.md is missing")
    else:
        text = skill.read_text(encoding="utf-8")
        if not re.match(r"^---\n(?:.*\n)*?name:\s*ui-design\s*$(?:.*\n)*?---", text, re.M):
            errors.append("SKILL.md: frontmatter must declare name: ui-design")
        if "description:" not in text.split("---", 2)[1] if text.count("---") >= 2 else True:
            errors.append("SKILL.md: frontmatter must declare description")
        for flag in ("--report-only", "--platform", "--scope", "--deep"):
            if flag not in text:
                errors.append(f"SKILL.md: missing required flag documentation {flag}")
        for ref in ("rules.md", "sources.md", "catalog.md", "web.md", "android.md", "ios.md", "profile-tips.md"):
            if ref not in text:
                errors.append(f"SKILL.md: does not mention reference {ref}")

    # SKILL.md links into references/ too, so a broken workflow link must fail as well.
    linked_docs = ([skill] if skill.exists() else []) + sorted(REFS.glob("*.md"))
    for md in linked_docs:
        text = md.read_text(encoding="utf-8")
        for target in re.findall(r"!?\[[^\]]*\]\(([^)]+)\)", text):
            if target.startswith(("http://", "https://", "mailto:", "#")):
                continue
            path_part = target.split("#", 1)[0]
            if not path_part:
                continue
            resolved = (md.parent / path_part).resolve()
            if not resolved.exists():
                errors.append(f"{md.relative_to(ROOT)}: broken local link target {target!r}")
    catalog_text = (REFS / "catalog.md").read_text(encoding="utf-8")
    if "**68 canonical rules**" not in catalog_text:
        errors.append("catalog.md: expected '**68 canonical rules**' summary")
    for word in ("Source snapshot", "Thread resources", "Primary standards", "Known limits"):
        if word not in catalog_text:
            errors.append(f"catalog.md: missing section/content {word!r}")


def check_no_media(errors: list[str]) -> None:
    for path in ROOT.rglob("*"):
        if path.is_file() and path.suffix.lower() in MEDIA_SUFFIXES:
            errors.append(f"{path.relative_to(ROOT)}: media files must not be committed with the skill")


def main() -> int:
    errors: list[str] = []
    rules = parse_rules(errors)
    parse_source_maps(errors, rules)
    check_script_coverage(errors, rules)
    check_sources_metadata(errors)
    check_skill_and_links(errors)
    check_no_media(errors)

    if errors:
        print(f"validate_kb.py: {len(errors)} error(s)", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        return 1
    print(
        f"validate_kb.py: OK — {len(rules)} canonical rules, 50 video tips, 53 gwevans bullets, "
        "16 profile notes, script coverage and local links validated"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
