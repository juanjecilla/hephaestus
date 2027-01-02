#!/usr/bin/env python3
"""Validate the ui-design knowledge base and its script rule coverage.

Checks:
- canonical rule table shape, unique IDs, expected category counts, and source codes;
- all 50 video tips and 53 gwevans bullets are mapped once to existing rules;
- every mapped rule cites its source code, every cited code is in a map, and the map
  row of every cited video or gwevans code lists the rule that cites it;
- profile tip references exist;
- each script's declared rule IDs are well formed, exist and match the rules.md Check column;
- local Markdown links resolve, fragments included (a heading or an explicit anchor);
- no video/image media was committed with the skill.

Exit 0 when valid, 1 with errors otherwise.
"""

from __future__ import annotations

import ast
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
# Video and image formats, vector ones included: the skill links to its sources, it never ships them.
MEDIA_SUFFIXES = {
    # video
    ".mp4", ".m4v", ".mov", ".webm", ".mkv", ".avi", ".wmv", ".flv", ".ogv", ".mpg", ".mpeg", ".3gp",
    # raster and vector images
    ".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif", ".apng", ".svg", ".svgz", ".bmp", ".ico",
    ".tif", ".tiff", ".heic", ".heif", ".jxl",
}
# A data row of a canonical rule table: everything between the pipes of a `| ... |` line.
TABLE_ROW_RE = re.compile(r"^\|(.*)\|\s*$")
# A Check cell names its checkers after `script:`, separated by commas, up to a `;` (then `agent`).
CHECK_SCRIPTS_RE = re.compile(r"\bscript\s*:\s*([^;|]*)")
RULE_TABLE_HEADER = ["ID", "Rule and fix", "Exceptions", "Sources", "Check"]


def parse_rules(errors: list[str]) -> dict[str, dict[str, str]]:
    text = (REFS / "rules.md").read_text(encoding="utf-8")
    rules: dict[str, dict[str, str]] = {}
    # Every row of every canonical table is read first, whatever its first cell holds, and only
    # then is its ID checked: a pattern that picked the rows would drop a malformed one unseen.
    in_table = False
    for lineno, line in enumerate(text.splitlines(), 1):
        row = TABLE_ROW_RE.match(line.strip())
        if not row:
            in_table = False
            continue
        cells = [c.strip() for c in row.group(1).split("|")]
        if cells == RULE_TABLE_HEADER:
            in_table = True
            continue
        if not in_table or all(re.fullmatch(r":?-{3,}:?", c) for c in cells):
            continue
        rule_id = cells[0]
        if not RULE_RE.match(rule_id):
            errors.append(f"rules.md:{lineno}: invalid rule ID {rule_id!r} in the canonical table")
            continue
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

    # The other direction: a rule may cite a video tip or a gwevans bullet only if that source's
    # map row lists the rule, so a reader can trace every citation back through the map.
    source_maps = {**video_map, **gwevans_map}
    for rid, row in rules.items():
        for code in [c.strip() for c in row["sources"].split(",") if c.strip()]:
            if code in source_maps and rid not in source_maps[code]:
                errors.append(f"rules.md: {rid} cites {code}, but sources.md maps {code} only to {', '.join(source_maps[code])}")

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


def checker_names(check: str) -> set[str]:
    """The complete checker names a Check cell lists: `script: scan_web, audit_browser; agent`.

    Names are compared whole, so `scan_web_typo` is not `scan_web`.
    """
    names: set[str] = set()
    for listing in CHECK_SCRIPTS_RE.findall(check):
        names.update(name.strip() for name in listing.split(",") if name.strip())
    return names


def has_agent_check(check: str) -> bool:
    """Whether a Check cell lists the `agent` path: one of its `;`-separated parts is `agent`."""
    return any(part.strip() == "agent" for part in check.split(";"))


def table_first_cells(text: str, heading: str) -> set[str]:
    """First cells of the table rows directly under `heading`, up to the next heading of any level.

    A child heading ends the section too: `### Video media verified` under `## Source register`
    has its own S1 row, which must not stand in for a missing register row.
    """
    cells: set[str] = set()
    inside = False
    for line in text.splitlines():
        if re.match(r" {0,3}#{1,6}(?:[ \t]|$)", line):
            inside = line.strip() == heading
            continue
        if inside:
            row = TABLE_ROW_RE.match(line.strip())
            if row:
                cells.add(row.group(1).split("|")[0].strip())
    return cells


def python_rules(text: str) -> set[str]:
    """The strings of a Python scanner's top-level `RULES = {...}`, read as Python reads them.

    The assignment is parsed with `ast` and evaluated with `literal_eval`, so a commented-out entry
    (`# "copy-05",`) is not declared, exactly as the scanner itself does not declare it.
    """
    for node in ast.parse(text).body:
        targets = node.targets if isinstance(node, ast.Assign) else [node.target] if isinstance(node, ast.AnnAssign) else []
        if any(isinstance(target, ast.Name) and target.id == "RULES" for target in targets) and node.value is not None:
            value = ast.literal_eval(node.value)
            return {str(item) for item in value}
    return set()


# What `strip_js_comments` acts on: a comment opener or a string quote.
JS_COMMENT_STOP_RE = re.compile(r"//|/\*|[\"'`]")


def strip_js_comments(block: str) -> str:
    """`block` without its `//` and `/* */` comments; a quoted string is kept whole, comment-like text and all."""
    out: list[str] = []
    i, n = 0, len(block)
    while i < n:
        stop = JS_COMMENT_STOP_RE.search(block, i)
        if stop is None:
            out.append(block[i:])
            break
        out.append(block[i : stop.start()])
        i = stop.start()
        if block.startswith("//", i):
            end = block.find("\n", i)
            i = n if end == -1 else end
        elif block.startswith("/*", i):
            end = block.find("*/", i + 2)
            i = n if end == -1 else end + 2
        else:
            quote, j = block[i], i + 1
            while j < n and block[j] != quote:
                j += 2 if block[j] == "\\" else 1
            out.append(block[i : j + 1])
            i = j + 1
    return "".join(out)


def parse_script_rules() -> dict[str, set[str]]:
    implemented: dict[str, set[str]] = {}
    for filename, short_name in SCRIPT_FILES.items():
        text = (SCRIPTS / filename).read_text(encoding="utf-8")
        if filename.endswith(".py"):
            implemented[short_name] = python_rules(text)
            continue
        block_match = re.search(r"RULE_IDS\s*=\s*\[(.*?)\]", text, re.S)
        block = strip_js_comments(block_match.group(1)) if block_match else ""
        # Every quoted entry is read, not only the ones shaped like a rule ID: a filter here would
        # drop `"copy-999"` or `"copy-1"` before the checks below could reject it. Comments are
        # gone first, so `// "copy-05",` declares nothing.
        implemented[short_name] = set(re.findall(r"""["']([^"'\n]*)["']""", block))
    return implemented


def check_script_coverage(errors: list[str], rules: dict[str, dict[str, str]]) -> None:
    implemented = parse_script_rules()
    known = set(SCRIPT_FILES.values())
    for rid, row in rules.items():
        for name in sorted(checker_names(row["check"]) - known):
            errors.append(f"rules.md: {rid} names unknown checker {name!r} in its Check column")
    for script_name, ids in implemented.items():
        for rid in sorted(ids):
            if not RULE_RE.match(rid):
                errors.append(f"{script_name}: malformed rule ID {rid!r}")
            elif rid not in rules:
                errors.append(f"{script_name}: implements unknown rule {rid}")
        for rid, row in rules.items():
            mentions = script_name in checker_names(row["check"])
            is_implemented = rid in ids
            if mentions and not is_implemented:
                errors.append(f"rules.md: {rid} says {script_name} checks it, but {script_name} does not implement it")
            if is_implemented and not mentions:
                errors.append(f"rules.md: {rid} is implemented by {script_name} but its Check column does not mention it")
    # Every rule needs at least one recognised check path: the `agent` token, or a known checker
    # named after `script:`. A cell of `script:` alone, or of unknown names only, is no path.
    for rid, row in rules.items():
        if not (has_agent_check(row["check"]) or checker_names(row["check"]) & known):
            errors.append(f"rules.md: {rid} has no check path (needs `agent` or a known checker)")


def check_sources_metadata(errors: list[str]) -> None:
    text = (REFS / "sources.md").read_text(encoding="utf-8")
    # Each ID is looked up in its own table only: S1 also heads a row of "Video media verified".
    register = table_first_cells(text, "## Source register")
    for sid in [f"S{i}" for i in range(1, 11)]:
        if sid not in register:
            errors.append(f"sources.md: missing source register entry {sid}")
    resources = table_first_cells(text, "### Linked resources (S10)")
    for rid in [f"R{i}" for i in range(1, 13)]:
        if rid not in resources:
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


# A companion skill SKILL.md tells the agent to keep beside this one: `<skill-dir>/../<name>/`.
COMPANION_RE = re.compile(r"<skill-dir>/\.\./([a-z0-9][a-z0-9-]*)/")
# A sibling skill a companion's own commands call: `skills/<name>/scripts/...`.
COMPANION_CALL_RE = re.compile(r"\bskills/([a-z0-9][a-z0-9-]*)/")


def check_companions(errors: list[str], skill_text: str) -> None:
    """Every companion folder SKILL.md names exists beside the skill, and names every folder they call.

    A companion's commands (`skills/talkback-speak/scripts/speak.py`) are followed one level, and
    further from each folder they reach: a folder one of them needs, which SKILL.md does not tell
    the agent to copy, leaves a copied install with steps that fail on a missing path.
    """
    named = set(COMPANION_RE.findall(skill_text))
    pending = sorted(named)
    reached: set[str] = set()
    while pending:
        name = pending.pop()
        if name in reached:
            continue
        reached.add(name)
        companion = ROOT.parent / name / "SKILL.md"
        if not companion.exists():
            errors.append(f"SKILL.md: companion folder {name!r} is not installed next to the skill ({companion.parent})")
            continue
        for called in COMPANION_CALL_RE.findall(companion.read_text(encoding="utf-8")):
            if called == ROOT.name:
                continue
            if called not in named:
                errors.append(f"SKILL.md: companion {name!r} calls {called!r}, which SKILL.md does not name as a folder to copy")
            pending.append(called)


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

        check_companions(errors, text)

    # SKILL.md links into references/ too, so a broken workflow link must fail as well.
    linked_docs = ([skill] if skill.exists() else []) + sorted(REFS.glob("*.md"))
    anchor_cache: dict[Path, set[str]] = {}
    for md in linked_docs:
        text = md.read_text(encoding="utf-8")
        # Link text holds no bracket, so a run of `[` is not rescanned from each one.
        for target in re.findall(r"!?\[[^\][]*\]\(([^()\s]+)(?:\s+\"[^\"]*\")?\)", text):
            if target.startswith(("http://", "https://", "mailto:")):
                continue
            path_part, _, fragment = target.partition("#")
            # A fragment-only link points into the document it is written in.
            resolved = (md.parent / path_part).resolve() if path_part else md.resolve()
            if not resolved.exists():
                errors.append(f"{md.relative_to(ROOT)}: broken local link target {target!r}")
                continue
            if fragment and resolved.suffix.lower() == ".md":
                if resolved not in anchor_cache:
                    anchor_cache[resolved] = markdown_anchors(resolved.read_text(encoding="utf-8"))
                if fragment not in anchor_cache[resolved]:
                    errors.append(
                        f"{md.relative_to(ROOT)}: link {target!r} names no heading or anchor in {resolved.name}"
                    )
    catalog_text = (REFS / "catalog.md").read_text(encoding="utf-8")
    if "**68 canonical rules**" not in catalog_text:
        errors.append("catalog.md: expected '**68 canonical rules**' summary")
    for word in ("Source snapshot", "Thread resources", "Primary standards", "Known limits"):
        if word not in catalog_text:
            errors.append(f"catalog.md: missing section/content {word!r}")


def heading_slug(heading: str) -> str:
    """GitHub's anchor for a heading: lower case, punctuation dropped, each space a hyphen."""
    text = re.sub(r"<[^<>]+>", "", heading)  # inline HTML
    text = re.sub(r"!?\[([^\][]*)\]\([^()]*\)", r"\1", text)  # a link keeps its text
    text = text.replace("`", "").strip().lower()
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


def markdown_anchors(text: str) -> set[str]:
    """Every fragment a Markdown file answers to: heading slugs (`-1`, `-2` for repeats) and HTML ids."""
    anchors: set[str] = set()
    counts: dict[str, int] = {}
    in_fence = False
    for line in text.splitlines():
        if line.lstrip().startswith(("```", "~~~")):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        heading = re.match(r" {0,3}#{1,6}(?:[ \t]|$)", line)
        if heading:
            title = line[heading.end() :].rstrip()
            # An optional closing run of `#` goes, but only after a space (`C#` keeps its hash).
            unhashed = title.rstrip("#")
            if unhashed != title and (not unhashed or unhashed[-1] in " \t"):
                title = unhashed
            slug = heading_slug(title)
            seen = counts.get(slug, 0)
            counts[slug] = seen + 1
            anchors.add(slug if seen == 0 else f"{slug}-{seen}")
    anchors.update(re.findall(r"""<a\s[^<>]*?\b(?:id|name)\s*=\s*["']([^"'<>]+)["']""", text, re.I))
    return anchors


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
