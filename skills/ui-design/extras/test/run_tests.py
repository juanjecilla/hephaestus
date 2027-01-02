#!/usr/bin/env python3
"""Run ui-design deterministic tests (stdlib + local headless Chrome if present).

Usage:
  python3 skills/ui-design/extras/test/run_tests.py

Covers:
- static scanner positive/negative fixtures for web, Compose, SwiftUI;
- JSON output, --only filtering, --strict exit codes, invalid flags/paths;
- audit_browser.js in headless Chrome on positive/negative fixtures (skipped without Chrome),
  and its pure parts (copy patterns, CLS session windows) in Node (skipped without Node);
- comment and string masking for web, Kotlin and Swift, as invariant tables;
- a runtime bound on adversarial inputs for every scanner;
- validate_kb.py, with negative tests that each mutate a copy of the KB.
"""

from __future__ import annotations

import html
import importlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

TEST_DIR = Path(__file__).resolve().parent
SKILL_ROOT = TEST_DIR.parents[1]
SCRIPTS = SKILL_ROOT / "scripts"
FIXTURES = TEST_DIR / "fixtures"

WEB_RULES = {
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
COMPOSE_RULES = {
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
SWIFT_RULES = {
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
BROWSER_RULES = {
    "behavior-02",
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
    "hierarchy-02",
    "hierarchy-03",
    "layout-07",
    "layout-09",
    "layout-10",
    "layout-11",
    "layout-12",
    "layout-13",
    "visual-01",
    "visual-02",
    "visual-03",
    "visual-04",
    "visual-05",
    "visual-09",
    "visual-10",
    "visual-11",
    "visual-12",
    "visual-13",
    "visual-14",
}

results: list[tuple[str, bool, str]] = []


def run_cmd(args: list[str], timeout: int = 90) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout)


def run_scanner(scanner: str, fixture: str, extra: list[str] | None = None) -> subprocess.CompletedProcess:
    return run_cmd(
        [sys.executable, str(SCRIPTS / scanner), *(extra or []), str(FIXTURES / fixture)]
    )


def json_scan(scanner: str, fixture: str, extra: list[str] | None = None) -> tuple[int, dict]:
    proc = run_scanner(scanner, fixture, ["--json", *(extra or [])])
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise AssertionError(
            f"invalid JSON from {scanner}: {exc}\nstdout={proc.stdout[:400]}\nstderr={proc.stderr[:400]}"
        ) from exc
    return proc.returncode, payload


def assert_findings_match_summary(payload: dict, label: str) -> None:
    """The listed findings must be exactly what the summary counts.

    An empty findings array with a non-zero summary is a silent pass: every per-finding
    check below it runs zero times. The summary alone is not enough evidence.
    """
    summary = payload["summary"]
    listed = len(payload["findings"])
    assert listed == summary["total"], (
        f"{label}: {listed} finding(s) listed but summary.total is {summary['total']}"
    )
    per_rule: dict[str, int] = {}
    for item in payload["findings"]:
        per_rule[item["rule"]] = per_rule.get(item["rule"], 0) + 1
    assert per_rule == summary["byRule"], (
        f"{label}: findings per rule {per_rule} differ from summary.byRule {summary['byRule']}"
    )


BROWSER_DISPLAY_CAP = 30  # audit_browser.js MAX_PER_RULE


def assert_browser_findings_match_summary(report: dict, label: str) -> None:
    """Each rule's listed findings must be what its summary count allows: all of them, up to the cap.

    Comparing totals alone lets a finding carry the wrong rule: relabel a copy-05 finding as copy-07
    and the totals are unchanged.
    """
    summary = report["summary"]
    listed: dict[str, int] = {}
    for item in report["findings"]:
        listed[item["rule"]] = listed.get(item["rule"], 0) + 1
    expected = {rule: min(count, BROWSER_DISPLAY_CAP) for rule, count in summary["byRule"].items() if count}
    assert listed == expected, f"{label}: listed per rule {listed}, summary allows {expected}"
    assert summary["displayed"] == len(report["findings"]), label
    assert summary["total"] == sum(summary["byRule"].values()), f"{label}: total must count every candidate"
    over = sorted(rule for rule, count in summary["byRule"].items() if count > BROWSER_DISPLAY_CAP)
    assert sorted(summary["rulesWithMoreCandidates"]) == over, f"{label}: {summary['rulesWithMoreCandidates']} vs {over}"


def test_browser_summary_check_catches_relabelled_findings() -> None:
    # A synthetic report, so the check itself is pinned even where no browser is installed.
    report = {
        "summary": {"total": 33, "displayed": 32, "byRule": {"copy-05": 2, "layout-07": 31}, "rulesWithMoreCandidates": ["layout-07"]},
        "findings": [{"rule": "copy-05"}, {"rule": "copy-05"}] + [{"rule": "layout-07"}] * 30,
    }
    assert_browser_findings_match_summary(report, "valid")
    broken = [
        ("relabelled copy-05 as copy-07", lambda r: r["findings"].__setitem__(0, {"rule": "copy-07"})),
        ("a capped rule lists fewer than the cap", lambda r: r["findings"].pop()),
        ("a finding dropped from an uncapped rule", lambda r: r["findings"].pop(0)),
        ("a capped rule not reported as capped", lambda r: r["summary"].__setitem__("rulesWithMoreCandidates", [])),
    ]
    for name, mutate in broken:
        mutated = json.loads(json.dumps(report))
        mutate(mutated)
        try:
            assert_browser_findings_match_summary(mutated, name)
        except AssertionError:
            continue
        raise AssertionError(f"summary check passed a broken report: {name}")


def scan_target(scanner: str, target: Path | str, extra: list[str] | None = None, cwd: Path | None = None):
    """Run a scanner on any path (not only fixtures), returning (exit code, JSON payload)."""
    proc = subprocess.run(
        [sys.executable, str(SCRIPTS / scanner), "--json", *(extra or []), str(target)],
        capture_output=True,
        text=True,
        timeout=90,
        cwd=cwd,
    )
    payload = json.loads(proc.stdout) if proc.stdout.strip() else {}
    return proc.returncode, payload


def load_script(name: str):
    sys.path.insert(0, str(SCRIPTS))
    try:
        return importlib.import_module(name)
    finally:
        sys.path.pop(0)


def find_chrome() -> str | None:
    env = os.environ.get("CHROME_BIN")
    if env and Path(env).exists():
        return env
    candidates = [
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/usr/bin/google-chrome",
        "/usr/bin/chromium",
        "/usr/bin/chromium-browser",
    ]
    for candidate in candidates:
        if Path(candidate).exists():
            return candidate
    for name in ("google-chrome", "chromium", "chromium-browser", "chrome"):
        found = shutil.which(name)
        if found:
            return found
    return None


def run_browser_audit(chrome: str, fixture_name: str) -> dict:
    audit_js = (SCRIPTS / "audit_browser.js").read_text(encoding="utf-8")
    fixture = (FIXTURES / fixture_name).read_text(encoding="utf-8")
    harness = (
        "<script>"
        + audit_js
        + "</script><script>(function(){"
        "if(typeof window.__uiAudit!=='function'){throw new Error('missing __uiAudit');}"
        "if(typeof window.__uiAudit.watchLayoutShift!=='function'){throw new Error('missing watchLayoutShift');}"
        "var report=window.__uiAudit();"
        "var pre=document.createElement('pre');pre.id='__ui_audit_result__';"
        "pre.textContent='AUDIT_JSON_START'+JSON.stringify(report)+'AUDIT_JSON_END';"
        "document.body.appendChild(pre);"
        "})();</script>"
    )
    doc = fixture.replace("</body>", harness + "\n</body>")
    if doc == fixture:
        raise AssertionError(f"{fixture_name} has no </body>")
    temp_path = None
    try:
        with tempfile.NamedTemporaryFile("w", suffix=".html", encoding="utf-8", delete=False) as handle:
            handle.write(doc)
            temp_path = Path(handle.name)
        proc = run_cmd(
            [
                chrome,
                "--headless=new",
                "--disable-gpu",
                "--no-sandbox",
                "--disable-dev-shm-usage",
                "--virtual-time-budget=3000",
                "--dump-dom",
                temp_path.resolve().as_uri(),
            ],
            timeout=90,
        )
    finally:
        if temp_path:
            temp_path.unlink(missing_ok=True)
    if proc.returncode != 0:
        raise AssertionError(f"Chrome failed ({proc.returncode}): {proc.stderr[:500]}")
    match = re.search(r'<pre id="__ui_audit_result__">(.*?)</pre>', proc.stdout, re.S)
    if not match:
        raise AssertionError(
            f"audit result not found in dumped DOM; stdout sample={proc.stdout[:500]!r}"
        )
    raw = html.unescape(re.sub(r"<[^>]+>", "", match.group(1)))
    raw = raw.replace("AUDIT_JSON_START", "").replace("AUDIT_JSON_END", "")
    return json.loads(raw)


# Every finding each positive fixture must give, as (file, line, rule), compared exactly: a line that
# carries two rules (an icon with a vague contentDescription, a gradient and a coloured shadow of the
# same rule on two lines) fails a test if either detection is removed, not only if the rule vanishes.
POSITIVE_LOCATIONS = {
    "web-positive": {
        ("App.tsx", 1, "visual-05"), ("App.tsx", 5, "behavior-07"), ("App.tsx", 5, "visual-11"),
        ("App.tsx", 6, "copy-07"), ("App.tsx", 7, "copy-14"), ("App.tsx", 8, "copy-12"),
        ("App.tsx", 9, "copy-11"), ("App.tsx", 10, "copy-08"), ("App.tsx", 11, "copy-09"),
        ("App.tsx", 12, "copy-13"), ("App.tsx", 13, "copy-05"), ("App.tsx", 14, "behavior-09"),
        ("App.tsx", 15, "visual-05"),
        ("styles.css", 2, "visual-01"), ("styles.css", 6, "visual-02"), ("styles.css", 10, "visual-03"),
        ("styles.css", 14, "visual-02"), ("styles.css", 14, "visual-11"), ("styles.css", 17, "copy-07"),
        ("styles.css", 24, "behavior-07"), ("styles.css", 28, "behavior-09"), ("styles.css", 31, "visual-03"),
    },
    "compose-positive": {
        ("Main.kt", 1, "visual-05"), ("Main.kt", 7, "visual-03"), ("Main.kt", 8, "visual-02"),
        ("Main.kt", 9, "copy-05"), ("Main.kt", 10, "visual-05"), ("Main.kt", 10, "copy-05"),
        ("Main.kt", 11, "copy-08"), ("Main.kt", 12, "copy-09"), ("Main.kt", 13, "copy-11"),
        ("Main.kt", 14, "copy-12"), ("Main.kt", 15, "copy-13"), ("Main.kt", 16, "copy-14"),
        ("Main.kt", 17, "behavior-06"),
    },
    "swift-positive": {
        ("View.swift", 6, "visual-05"), ("View.swift", 7, "visual-02"), ("View.swift", 8, "visual-02"),
        ("View.swift", 10, "visual-03"), ("View.swift", 11, "copy-05"), ("View.swift", 12, "copy-08"),
        ("View.swift", 13, "copy-09"), ("View.swift", 14, "copy-11"), ("View.swift", 15, "copy-12"),
        ("View.swift", 16, "copy-13"), ("View.swift", 17, "copy-14"),
    },
}


def assert_static_scanner(scanner: str, positive: str, negative: str, expected_rules: set[str]) -> None:
    code, payload = json_scan(scanner, positive)
    full_findings = payload["findings"]
    locations = {(Path(f["path"]).name, f["line"], f["rule"]) for f in payload["findings"]}
    expected_locations = POSITIVE_LOCATIONS[positive]
    assert locations == expected_locations, (
        f"{scanner} {positive}: missing {sorted(expected_locations - locations)}, "
        f"unexpected {sorted(locations - expected_locations)}"
    )
    assert code == 0, f"{scanner} advisory run should exit 0, got {code}"
    assert payload["tool"] == scanner, f"wrong tool field: {payload['tool']}"
    assert payload["strict"] is False
    assert set(payload["implementedRules"]) == expected_rules, (
        f"{scanner} implementedRules mismatch: {set(payload['implementedRules']) ^ expected_rules}"
    )
    found = set(payload["summary"]["byRule"])
    assert found == expected_rules, (
        f"{scanner} positive fixture missed {sorted(expected_rules - found)}, "
        f"extra {sorted(found - expected_rules)}"
    )
    for item in payload["findings"]:
        assert set(item) == {"rule", "path", "line", "evidence"}, f"bad finding shape: {item}"
        assert item["rule"] in expected_rules
        assert item["evidence"].strip()
    assert payload["filesScanned"] >= 1
    assert_findings_match_summary(payload, f"{scanner} positive")

    code, payload = json_scan(scanner, negative)
    assert code == 0, f"{scanner} negative advisory should exit 0"
    assert payload["summary"]["total"] == 0, (
        f"{scanner} negative fixture produced findings: {payload['findings']}"
    )
    assert payload["summary"]["byRule"] == {}

    proc = run_scanner(scanner, positive, ["--strict"])
    assert proc.returncode == 1, f"{scanner} --strict positive should exit 1, got {proc.returncode}"
    assert "Advisory candidates only" in proc.stdout or "candidate" in proc.stdout

    proc = run_scanner(scanner, negative, ["--strict"])
    assert proc.returncode == 0, f"{scanner} --strict negative should exit 0, got {proc.returncode}"

    code, payload = json_scan(scanner, positive, ["--only", "copy-05,visual-02"])
    assert code == 0
    assert set(payload["summary"]["byRule"]) == {"copy-05", "visual-02"}, (
        f"{scanner} --only filter leaked rules: {payload['summary']['byRule']}"
    )
    assert payload["only"] == ["copy-05", "visual-02"]
    assert payload["findings"], f"{scanner} --only run listed no findings"
    assert_findings_match_summary(payload, f"{scanner} --only")
    # --only filters, it never truncates: every finding of the selected rules in the full run is
    # listed, each as often, so a filter that kept one finding per rule or per file fails here.
    def finding_key(f: dict) -> tuple:
        return (f["path"], f["line"], f["rule"], f["evidence"])

    for selected in ({"copy-05", "visual-02"}, {"copy-05"}):
        expected_only = Counter(finding_key(f) for f in full_findings if f["rule"] in selected)
        if selected == {"copy-05", "visual-02"}:
            only_payload = payload
        else:
            code, only_payload = json_scan(scanner, positive, ["--only", "copy-05"])
            assert code == 0
        got_only = Counter(finding_key(f) for f in only_payload["findings"])
        assert got_only == expected_only, (
            f"{scanner} --only {sorted(selected)}: missing {sorted((expected_only - got_only).elements())}, "
            f"unexpected {sorted((got_only - expected_only).elements())}"
        )

    proc = run_scanner(scanner, positive, ["--strict", "--only", "copy-05"])
    assert proc.returncode == 1, f"{scanner} strict --only should exit 1"
    assert "[visual-02]" not in proc.stdout
    # The text report lists every copy-05 finding too, one line each.
    copy05_lines = [line for line in proc.stdout.splitlines() if "[copy-05]" in line]
    expected_copy05 = sum(1 for f in full_findings if f["rule"] == "copy-05")
    assert len(copy05_lines) == expected_copy05, (
        f"{scanner} strict --only copy-05 printed {len(copy05_lines)} findings, expected {expected_copy05}"
    )

    proc = run_scanner(scanner, positive, ["--only", "copy-99"])
    assert proc.returncode == 2, f"{scanner} unknown --only should exit 2, got {proc.returncode}"
    assert "unknown or unimplemented rule" in proc.stderr

    proc = run_cmd([sys.executable, str(SCRIPTS / scanner), "/definitely/not/a/real/path"])
    assert proc.returncode == 2, f"{scanner} missing path should exit 2, got {proc.returncode}"
    assert "path not found" in proc.stderr


def test_web_scanner() -> None:
    assert_static_scanner("scan_web.py", "web-positive", "web-negative", WEB_RULES)


def test_compose_scanner() -> None:
    assert_static_scanner("scan_compose_ui.py", "compose-positive", "compose-negative", COMPOSE_RULES)


def test_swift_scanner() -> None:
    assert_static_scanner("scan_swiftui.py", "swift-positive", "swift-negative", SWIFT_RULES)


def test_browser_audit() -> None:
    chrome = find_chrome()
    if not chrome:
        raise SkipTest("headless Chrome not found; set CHROME_BIN to run browser tests")
    positive = run_browser_audit(chrome, "browser-positive.html")
    assert positive["tool"] == "ui-design/audit_browser.js"
    assert positive["version"] == 1
    assert positive["summary"]["note"].startswith("Advisory candidates only")
    found = set(positive["summary"]["byRule"])
    assert found == BROWSER_RULES, (
        f"browser positive missed {sorted(BROWSER_RULES - found)}, "
        f"extra {sorted(found - BROWSER_RULES)}"
    )
    assert_browser_findings_match_summary(positive, "browser positive")
    for item in positive["findings"]:
        assert set(item) == {"rule", "selector", "evidence"}, f"bad browser finding shape: {item}"
        assert item["rule"] in BROWSER_RULES
        assert item["evidence"].strip()
    assert positive["facts"]["uniqueFontSizes"] and len(positive["facts"]["uniqueFontSizes"]) > 5
    assert positive["viewport"]["width"] > 0
    assert positive["viewport"]["height"] > 0

    # Capped case: 35 gradient boxes exceed MAX_PER_RULE (30). The total still counts 35,
    # and only 30 entries are listed.
    with tempfile.TemporaryDirectory() as tmp:
        capped_html = Path(tmp) / "capped.html"
        # The first box has a digit-leading id: its selector must be a valid escaped CSS selector.
        boxes = '<div id="123" style="width:40px;height:20px;background-image:linear-gradient(red,blue)"></div>' + "".join(
            '<div style="width:40px;height:20px;background-image:linear-gradient(red,blue)"></div>'
            for _ in range(34)
        )
        capped_html.write_text(f"<!doctype html><html><body>{boxes}</body></html>", encoding="utf-8")
        capped = run_browser_audit(chrome, str(capped_html))
    assert_browser_findings_match_summary(capped, "browser capped")
    capped_summary = capped["summary"]
    assert capped_summary["byRule"]["visual-02"] == 35, capped_summary
    assert "visual-02" in capped_summary["rulesWithMoreCandidates"]
    assert sum(1 for f in capped["findings"] if f["rule"] == "visual-02") == 30
    assert capped_summary["total"] == sum(capped_summary["byRule"].values()) == 35
    assert capped_summary["displayed"] == len(capped["findings"])
    assert any(f["selector"] == r"#\31 23" for f in capped["findings"]), [f["selector"] for f in capped["findings"][:3]]

    # A row-header <th> must not hide the numeric data cells after it from layout-12.
    with tempfile.TemporaryDirectory() as tmp:
        table_html = Path(tmp) / "rowheader.html"
        rows = "".join(
            f'<tr><th scope="row">Row {i}</th><td>1,200.50</td><td>3.00</td></tr>' for i in range(4)
        )
        table_html.write_text(
            "<!doctype html><html><body><table><thead><tr><th>Name</th><th>Amount</th><th>Rate</th></tr></thead>"
            f"<tbody>{rows}</tbody></table></body></html>",
            encoding="utf-8",
        )
        table = run_browser_audit(chrome, str(table_html))
    assert_browser_findings_match_summary(table, "browser row-header table")
    assert table["summary"]["byRule"].get("layout-12", 0) >= 1, table["summary"]

    # A saturated oklch() glow is a coloured shadow like an rgb() one. The browser hands the
    # value back in oklch syntax, so only a colour conversion can see its chroma.
    oklch_glow = [
        f for f in positive["findings"] if f["rule"] == "visual-02" and "glow-oklch" in f["selector"]
    ]
    assert oklch_glow, [f["selector"] for f in positive["findings"] if f["rule"] == "visual-02"]
    # Each element of the fixture that should give a candidate, by the class its selector carries:
    # several share a rule (four visual-02 sources) or carry two, so a rule count cannot see a branch go.
    for rule, marker in (
        ("visual-02", "div.gradient"), ("visual-02", "div.glow:"), ("visual-02", "div.glow-oklch"),
        ("visual-02", "div.grid-pattern"), ("visual-11", "div.grid-pattern"),
        ("layout-09", "table.wrap-table"), ("layout-11", "table.wrap-table"), ("layout-11", "p.squeezed"),
        ("behavior-09", "::-webkit-scrollbar"), ("behavior-09", "div.scrollbox"),
    ):
        assert any(f["rule"] == rule and marker in f["selector"] for f in positive["findings"]), (rule, marker)

    # Every candidate is counted, past the 30-per-rule display cap and past 10 (the old stop).
    with tempfile.TemporaryDirectory() as tmp:
        claims_html = Path(tmp) / "claims.html"
        claims = "".join(f"<p>Trusted by {n} teams</p>" for n in range(1, 36))
        claims_html.write_text(f"<!doctype html><html><body>{claims}</body></html>", encoding="utf-8")
        claims_report = run_browser_audit(chrome, str(claims_html))
    assert_browser_findings_match_summary(claims_report, "browser claims")
    claims = claims_report["summary"]
    assert claims["byRule"]["copy-11"] == 35, claims
    assert claims["displayed"] == 30 and claims["total"] == sum(claims["byRule"].values()), claims
    assert "copy-11" in claims["rulesWithMoreCandidates"], claims

    # layout-07 pairs: 16 headings and 16 buttons staggered 1px apart give far more than 10 pairs.
    with tempfile.TemporaryDirectory() as tmp:
        pairs_html = Path(tmp) / "pairs.html"
        parts = []
        for i in range(16):
            parts.append(f'<h2 style="position:absolute;left:{100 + 2 * i}px;top:{i * 40}px">Heading {i}</h2>')
            parts.append(
                f'<button style="position:absolute;left:{101 + 2 * i}px;top:{i * 40 + 500}px">Open {i}</button>'
            )
        pairs_html.write_text(
            "<!doctype html><html><body style=\"margin:0\">" + "".join(parts) + "</body></html>",
            encoding="utf-8",
        )
        pairs_report = run_browser_audit(chrome, str(pairs_html))
    assert_browser_findings_match_summary(pairs_report, "browser pairs")
    pairs = pairs_report["summary"]
    assert pairs["byRule"].get("layout-07", 0) > 30, pairs
    assert "layout-07" in pairs["rulesWithMoreCandidates"], pairs

    # layout-09 counts rendered lines. "Ready" shares a row with a cell that wraps, so its box is
    # tall, but its own text is one line: it must not be reported. The wrapping cell must be.
    with tempfile.TemporaryDirectory() as tmp:
        rows_html = Path(tmp) / "rows.html"
        rows_html.write_text(
            "<!doctype html><html><head><style>td{font:16px/24px Arial;padding:0}</style></head><body>"
            '<table style="width:260px"><tbody>'
            '<tr><td>Ready</td><td style="width:60px">Several words that wrap across many narrow lines here</td></tr>'
            '<tr><td style="width:60px">Wraps across lines</td><td>Short</td></tr>'
            "</tbody></table></body></html>",
            encoding="utf-8",
        )
        rows = run_browser_audit(chrome, str(rows_html))
    assert_browser_findings_match_summary(rows, "browser rows")
    wrapped = [f["evidence"] for f in rows["findings"] if f["rule"] == "layout-09"]
    assert not any('"Ready"' in text or '"Short"' in text for text in wrapped), wrapped
    assert any('"Wraps across lines"' in text for text in wrapped), wrapped

    negative = run_browser_audit(chrome, "browser-negative.html")
    assert_browser_findings_match_summary(negative, "browser negative")
    assert negative["summary"]["total"] == 0, (
        f"browser negative fixture produced findings: {negative['findings']}"
    )
    assert negative["summary"]["byRule"] == {}
    assert len(negative["facts"]["uniqueFontSizes"]) <= 5
    assert negative["facts"]["filledPrimaryCandidates"] == 1


def test_validate_kb() -> None:
    proc = run_cmd([sys.executable, str(SCRIPTS / "validate_kb.py")])
    assert proc.returncode == 0, f"validate_kb failed: {proc.stdout}\n{proc.stderr}"
    assert "68 canonical rules" in proc.stdout
    assert "50 video tips" in proc.stdout
    assert "53 gwevans bullets" in proc.stdout

    # Negative test: a broken source map must fail with a clear error.
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp) / "ui-design"
        shutil.copytree(
            SKILL_ROOT,
            dest,
            ignore=shutil.ignore_patterns("__pycache__", "extras"),
        )
        sources = dest / "references" / "sources.md"
        text = sources.read_text(encoding="utf-8")
        text = text.replace(
            "| S1-P1-01 | No colored left borders | visual-01 |",
            "| S1-P1-01 | No colored left borders | visual-99 |",
        )
        sources.write_text(text, encoding="utf-8")
        bad = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
        assert bad.returncode == 1, f"broken KB should exit 1, got {bad.returncode}"
        assert "unknown rule visual-99" in bad.stderr
        assert "S1-P1-01" in bad.stderr

    # Negative test: a source-map row with an empty target cell must fail, not count as mapped.
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp) / "ui-design"
        shutil.copytree(SKILL_ROOT, dest, ignore=shutil.ignore_patterns("__pycache__", "extras"))
        sources = dest / "references" / "sources.md"
        text = sources.read_text(encoding="utf-8")
        original = "| S1-P1-01 | No colored left borders | visual-01 |"
        assert original in text
        sources.write_text(text.replace(original, "| S1-P1-01 | No colored left borders |  |"), encoding="utf-8")
        bad = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
        assert bad.returncode == 1, f"empty target should exit 1, got {bad.returncode}"
        assert "S1-P1-01 has no canonical-rule target" in bad.stderr


def load_common():
    sys.path.insert(0, str(SCRIPTS))
    try:
        import _common  # noqa: PLC0415 - scripts dir is not a package
    finally:
        sys.path.pop(0)
    return _common


def test_scanner_edge_cases() -> None:
    common = load_common()

    # A long run of backslashes with no closing quote must not backtrack exponentially.
    started = time.monotonic()
    assert common.segments_in_quotes('"' + "\\" * 40) == []
    assert time.monotonic() - started < 1.0, "quote extraction backtracks"
    assert common.segments_in_quotes('say "a\\"b" ok') == ['a\\"b']

    with tempfile.TemporaryDirectory() as tmp:
        # A selector's line is the line of its first non-space character, not the blank lines before it.
        css = Path(tmp) / "eyebrow.css"
        css.write_text(
            ".a { color: red; }\n\n\n.eyebrow {\n  text-transform: uppercase;\n  letter-spacing: 0.1em;\n}\n",
            encoding="utf-8",
        )
        payload = json_scan("scan_web.py", str(css))[1]
        copy07 = [f for f in payload["findings"] if f["rule"] == "copy-07"]
        assert [f["line"] for f in copy07] == [4], copy07

        # Zero means exactly 0 or 0px; 0.5em and 0.75rem leave the bar visible.
        scrollbar = Path(tmp) / "scrollbar.css"
        scrollbar.write_text(
            "::-webkit-scrollbar { width: 0.5em; }\n"
            "::-webkit-scrollbar { height: 0.75rem; }\n"
            "::-webkit-scrollbar { width: 0px; }\n"
            "::-webkit-scrollbar { height: 0; }\n"
            "::-webkit-scrollbar { width: 0.0; }\n"
            "::-webkit-scrollbar { max-width: 0; }\n",
            encoding="utf-8",
        )
        payload = json_scan("scan_web.py", str(scrollbar))[1]
        hidden = sorted(f["line"] for f in payload["findings"] if f["rule"] == "behavior-09")
        assert hidden == [3, 4, 5], hidden

        # An unreadable file is an I/O error (exit 2) that names the path, never an empty clean scan.
        if hasattr(os, "geteuid") and os.geteuid() != 0:
            locked = Path(tmp) / "locked.css"
            locked.write_text("p { color: red; }\n", encoding="utf-8")
            locked.chmod(0)
            try:
                proc = run_cmd([sys.executable, str(SCRIPTS / "scan_web.py"), str(locked)])
            finally:
                locked.chmod(0o600)
            assert proc.returncode == 2, f"unreadable file should exit 2, got {proc.returncode}"
            assert "cannot read" in proc.stderr and "locked.css" in proc.stderr


def test_findings_match_summary() -> None:
    _, payload = json_scan("scan_compose_ui.py", "compose-positive")
    assert payload["summary"]["total"] > 0
    assert_findings_match_summary(payload, "compose positive")
    emptied = dict(payload, findings=[])
    try:
        assert_findings_match_summary(emptied, "emptied")
    except AssertionError:
        pass
    else:
        raise AssertionError("an empty findings array with a non-zero summary passed the check")


def test_explicit_file_ignores_parent_directory_names() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        page = base / "build" / ".hidden" / "page.html"
        page.parent.mkdir(parents=True)
        page.write_text("<!doctype html><body><button>Submit</button></body>\n", encoding="utf-8")
        work = base / "work"
        work.mkdir()
        # Named explicitly from a sibling folder: the ../build and .hidden parents must not hide it.
        code, payload = scan_target("scan_web.py", "../build/.hidden/page.html", cwd=work)
        assert code == 0, code
        assert payload["summary"]["byRule"].get("copy-05") == 1, payload["summary"]
        # A directory scan keeps its exclusions, measured below the scanned root.
        code, payload = scan_target("scan_web.py", base / "build")
        assert code == 0 and payload["summary"]["total"] == 0, payload["summary"]


def test_directory_walk_prunes_excluded_dirs() -> None:
    common = load_common()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "src"
        for rel in ("a.css", "a/b.css", "a/z.css", "b.tsx", "node_modules/x/y.css", ".git/h.css", "a/build/c.css"):
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            (root / rel).write_text("x\n", encoding="utf-8")
        entered: list[str] = []
        real_walk = common.os.walk

        def spy(top, *args, **kwargs):
            for current, dirnames, filenames in real_walk(top, *args, **kwargs):
                entered.append(Path(current).relative_to(root).as_posix())
                yield current, dirnames, filenames

        common.os.walk = spy
        try:
            listed = [p.relative_to(root).as_posix() for p in common.iter_files([str(root)], {".css", ".tsx"})]
        finally:
            common.os.walk = real_walk
        # Excluded trees are never entered, and the order is the one sorted(rglob) gave.
        assert not any(part in ("node_modules", ".git", "build") for d in entered for part in d.split("/")), entered
        oracle = [
            p.relative_to(root).as_posix()
            for p in sorted(root.rglob("*"))
            if p.is_file() and not ({"node_modules", ".git", "build"} & set(p.relative_to(root).parts[:-1]))
        ]
        assert listed == oracle == ["a/b.css", "a/z.css", "a.css", "b.tsx"], (listed, oracle)


def test_web_button_labels() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "buttons.jsx"
        page.write_text(
            '<button aria-label="Confirm"><svg /></button>\n'
            '<button onClick={() => save()}>Submit</button>\n'
            # A handler with blocks nested to any depth still ends where its braces balance.
            '<button onClick={() => { if (a) { b() } }}>Submit</button>\n'
            '<button aria-label="Confirm" onClick={() => { if (a) { if (b) { c() } } }}><svg /></button>\n',
            encoding="utf-8",
        )
        _, payload = scan_target("scan_web.py", page)
    hits = {(f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05"}
    assert (1, 'aria-label "Confirm"') in hits, hits
    assert (2, 'button label "Submit"') in hits, hits
    assert (3, 'button label "Submit"') in hits, hits
    assert (4, 'aria-label "Confirm"') in hits, hits


def test_web_multiline_button_tags() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "Toolbar.tsx"
        page.write_text(
            "<button\n"
            "  onClick={() => save()}\n"
            ">\n"
            "  Submit\n"
            "</button>\n"
            "<button\n"
            '  aria-label="Confirm"\n'
            "  className=\"icon\"\n"
            "><svg /></button>\n",
            encoding="utf-8",
        )
        _, payload = scan_target("scan_web.py", page)
    hits = {(f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05"}
    assert (1, 'button label "Submit"') in hits, hits
    assert (6, 'aria-label "Confirm"') in hits, hits


def test_button_tag_pattern_is_linear() -> None:
    scan_web = load_script("scan_web")
    cases = {
        "unclosed braces": "<button " + "{" * 10000,
        "unclosed quote": "<button x=\"" + "a" * 10000,
        "unclosed brace per opener": "<button {" * 8000,
        "nested braces per opener": "<button {" * 5000 + "}" * 5000 + ">x<",
        "openers with no >": "<button " * 8000,
        "quoted > per opener": '<button title=">' * 8000,
        "buttons in a prop expression": "<a x={" + "<button " * 8000 + "}>",
    }
    for name, source in cases.items():
        started = time.monotonic()
        scan_web.button_labels(source)
        elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{name}: button tag scan is superlinear ({elapsed:.2f}s)"
    assert scan_web.button_labels(cases["unclosed braces"]) == []
    assert scan_web.button_labels(cases["unclosed quote"]) == []


def test_web_commented_out_buttons() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "Commented.tsx"
        page.write_text(
            '<!-- <button aria-label="Confirm">Submit</button> -->\n'
            "<!--\n"
            '<button aria-label="Y">Submit</button>\n'
            "-->\n"
            "{/* <button>Confirm</button> */}\n"
            "<button>Submit</button>\n",
            encoding="utf-8",
        )
        _, payload = scan_target("scan_web.py", page)
    hits = sorted((f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05")
    # Only the live button on line 6 is a candidate; the commented markup on lines 1-5 is not.
    assert hits == [(6, 'button label "Submit"')], hits


def test_button_text_pattern_is_linear_on_whitespace() -> None:
    scan_web = load_script("scan_web")
    # A run of blank lines before a JSX expression: the old overlapping-whitespace form took seconds here.
    worst = "<button>\n" + " \n" * 800 + "{label}</button>\n"
    started = time.monotonic()
    assert scan_web.button_labels(worst) == []
    elapsed = time.monotonic() - started
    assert elapsed < 1.0, f"button text pattern backtracks: {elapsed:.2f}s on 800 blank lines"
    # The capture still holds the label without its surrounding whitespace.
    labels = scan_web.button_labels("<button>\n   Submit  \n</button>")
    assert labels == ["Submit"], labels


def test_web_comment_markers_in_attribute_values() -> None:
    # Comment markers inside a quoted attribute value are text, so the live button keeps its candidate.
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "Marker.html"
        page.write_text('<button title="<!-- x -->">Submit</button>\n', encoding="utf-8")
        _, payload = scan_target("scan_web.py", page)
    hits = sorted((f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05")
    assert hits == [(1, 'button label "Submit"')], hits


def test_web_jsx_comment_stops_at_first_block_close() -> None:
    # A block comment opening a function body must not run on to a later JSX comment and blank the button.
    source = (
        "export function F() {\n"
        "  /* intro */\n"
        "  return (\n"
        "    <button>\n"
        "      Submit\n"
        "    </button>\n"
        "    {/* end */}\n"
        "  );\n"
        "}\n"
    )
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "Jsx.tsx"
        page.write_text(source, encoding="utf-8")
        _, payload = scan_target("scan_web.py", page)
    hits = sorted((f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05")
    assert hits == [(4, 'button label "Submit"')], hits


def test_web_blank_line_masking_is_linear() -> None:
    # Many blank lines before a live button: each line start must scan only its own indentation.
    scan_web = load_script("scan_web")
    worst = " \n" * 20000 + "<button>Submit</button>\n"
    started = time.monotonic()
    masked = scan_web.mask_markup_comments(worst)
    elapsed = time.monotonic() - started
    assert elapsed < 1.0, f"comment masking backtracks: {elapsed:.2f}s on 20000 blank lines"
    assert masked == worst, "masking changed text with no comment in it"
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "Blank.html"
        page.write_text(worst, encoding="utf-8")
        started = time.monotonic()
        findings = scan_web.scan_file(page)
        elapsed = time.monotonic() - started
    assert elapsed < 1.0, f"web scan backtracks: {elapsed:.2f}s on 20000 blank lines"
    assert any(f["rule"] == "copy-05" for f in findings), findings


def _blank(text: str) -> str:
    return "".join("\n" if char == "\n" else " " for char in text)


# (name, source, expected masked copy, expected copy-05 hits) for scan_web.mask_markup_comments.
# Every comment-masking case raised in review is a row; each branch of the masker fails one of them.
B = _blank
WEB_MASKING_CASES = [
    (
        "HTML comment on one line",
        '<!-- <button aria-label="Confirm">Submit</button> -->\n<button>Submit</button>\n',
        B('<!-- <button aria-label="Confirm">Submit</button> -->') + "\n<button>Submit</button>\n",
        [(2, 'button label "Submit"')],
    ),
    (
        "HTML comment across lines keeps its newlines",
        '<!--\n<button aria-label="Y">Submit</button>\n-->\n',
        B('<!--\n<button aria-label="Y">Submit</button>\n-->') + "\n",
        [],
    ),
    (
        "unterminated HTML comment runs to the end",
        "<!-- open <button>Submit</button>",
        B("<!-- open <button>Submit</button>"),
        [],
    ),
    (
        "JSX comment child",
        "{/* <button>Confirm</button> */}\n<button>Submit</button>\n",
        B("{/* <button>Confirm</button> */") + "}\n<button>Submit</button>\n",
        [(2, 'button label "Submit"')],
    ),
    (
        "JSX comment stops at its first block close",
        "  /* intro */\n  <button>\n    Submit\n  </button>\n  {/* end */}\n",
        "  " + B("/* intro */") + "\n  <button>\n    Submit\n  </button>\n  " + B("{/* end */") + "}\n",
        [(2, 'button label "Submit"')],
    ),
    (
        "block comment at a line start, unterminated",
        "/* x\n<button>Submit</button>",
        B("/* x\n<button>Submit</button>"),
        [],
    ),
    (
        "indented block comment keeps the code after it",
        "\t  /* <button>Submit</button> */ <button>Submit</button>\n",
        "\t  " + B("/* <button>Submit</button> */") + " <button>Submit</button>\n",
        [(1, 'button label "Submit"')],  # a closed leading comment hides nothing after it
    ),
    (
        "line comment at a line start",
        "  // <button>Submit</button>\n<button>OK</button>\n",
        "  " + B("// <button>Submit</button>") + "\n<button>OK</button>\n",
        [(2, 'button label "OK"')],
    ),
    (
        "mid-line // is a URL, not a comment",
        'const u = "http://x"; <button>Submit</button>\n',
        'const u = "http://x"; <button>Submit</button>\n',
        [(1, 'button label "Submit"')],
    ),
    (
        "comment markers in a quoted attribute value",
        '<button title="<!-- x -->">Submit</button>\n<button title=\'a /* y */\'>OK</button>\n',
        '<button title="<!-- x -->">Submit</button>\n<button title=\'a /* y */\'>OK</button>\n',
        [(1, 'button label "Submit"'), (2, 'button label "OK"')],
    ),
    (
        "block comment inside an attribute expression",
        "<div data-config={{ /* <button>Submit</button> */ }} />\n",
        "<div data-config={{ " + B("/* <button>Submit</button> */") + " }} />\n",
        [],
    ),
    (
        "block comment inside an arrow-function attribute",
        '<Button label="Submit" onClick={() => { /* <button>Submit</button> */ }} />\n',
        '<Button label="Submit" onClick={() => { ' + B("/* <button>Submit</button> */") + " }} />\n",
        [],
    ),
    (
        "line comment inside a three-level attribute expression",
        "<Button onClick={() => {\n  if (a) {\n    // <button>Submit</button>\n  }\n}} />\n",
        "<Button onClick={() => {\n  if (a) {\n    " + B("// <button>Submit</button>") + "\n  }\n}} />\n",
        [],
    ),
    (
        "comment between attributes",
        "<Button /* <button>Submit</button> */ disabled />\n",
        "<Button " + B("/* <button>Submit</button> */") + " disabled />\n",
        [],
    ),
    (
        "a /* inside an unquoted attribute value is not a comment",
        "<input accept=image/* name=q>\n<button>Submit</button>\n",
        "<input accept=image/* name=q>\n<button>Submit</button>\n",
        [(2, 'button label "Submit"')],
    ),
    (
        "line comment between attributes",
        "<Button\n  // <button>Submit</button>\n  disabled\n/>\n",
        "<Button\n  " + B("// <button>Submit</button>") + "\n  disabled\n/>\n",
        [],
    ),
    (
        "mid-line line comment after a nested brace in an expression",
        "<Button onClick={() => { if (a) { b() } // <button>Submit</button>\n}} />\n",
        "<Button onClick={() => { if (a) { b() } " + B("// <button>Submit</button>") + "\n}} />\n",
        [],
    ),
    (
        "an unclosed JS quote ends at its line, not at the next quote",
        '<Button onClick={() => f(\'a)\n} title="<!-- x -->">OK</Button>\n',
        '<Button onClick={() => f(\'a)\n} title="<!-- x -->">OK</Button>\n',
        [(1, 'button label "OK"')],
    ),
    (
        "JS strings in an attribute expression are kept",
        "<button onClick={() => log(\"/* no */\", '// no', `<!-- no --> // no`)}>Submit</button>\n",
        # A template embeds markup or CSS: its closed comment is masked, a mid-line `//` is text.
        "<button onClick={() => log(\"/* no */\", '// no', `" + B("<!-- no -->") + " // no`)}>Submit</button>\n",
        [(1, 'button label "Submit"')],
    ),
    (
        "URL string in an attribute expression",
        '<a href={"http://x"}>x</a> <button>Submit</button>\n',
        '<a href={"http://x"}>x</a> <button>Submit</button>\n',
        [(1, 'button label "Submit"')],
    ),
    (
        "a tag cut short by the next tag does not hide what follows",
        "a <b c <!-- <button>Submit</button> -->\n",
        "a <b c " + B("<!-- <button>Submit</button> -->") + "\n",
        [],
    ),
    (
        "an unclosed quote in a tag is read again as text",
        'x <b title="\n<!-- <button>Submit</button> -->\n',
        'x <b title="\n' + B("<!-- <button>Submit</button> -->") + "\n",
        [],
    ),
    (
        "a comparison is not a tag, and a JS string after it stays a string",
        'if (a <b) s = "<!-- <button>Submit</button> -->";\n',
        'if (a <b) s = "<!-- <button>Submit</button> -->";\n',
        [],  # the button is in an HTML comment inside the string, so it is not live markup either
    ),
    (
        "a comment opener in a JS string does not mask the markup after it",
        'const marker = "<!--";\nexport const F = () => <button>Submit</button>;\n',
        'const marker = "<!--";\nexport const F = () => <button>Submit</button>;\n',
        [(2, 'button label "Submit"')],
    ),
    (
        "a block comment opener in a JS string, then a button on the same line",
        "const a = '/*', b = `<!--`; <button>Submit</button>\n",
        "const a = '/*', b = `<!--`; <button>Submit</button>\n",
        [(1, 'button label "Submit"')],
    ),
    (
        "a string after return or => is a string",
        'function f() { return "<!--" }\nconst g = () => "<!--";\n<button>OK</button>\n',
        'function f() { return "<!--" }\nconst g = () => "<!--";\n<button>OK</button>\n',
        [(3, 'button label "OK"')],
    ),
    (
        "markup inside a JS string is still read for buttons",
        "el.innerHTML = '<button aria-label=\"Confirm\"><svg/></button><button>Submit</button>';\n",
        "el.innerHTML = '<button aria-label=\"Confirm\"><svg/></button><button>Submit</button>';\n",
        [(1, 'aria-label "Confirm"'), (1, 'button label "Submit"')],
    ),
    (
        "an apostrophe in prose is not a string opener",
        "<p>Don't <!-- <button>Submit</button> --></p>\n",
        "<p>Don't " + B("<!-- <button>Submit</button> -->") + "</p>\n",
        [],
    ),
    (
        "nested braces in a button handler do not hide its label",
        '<button onClick={() => { if (a) { b() } }} aria-label="Confirm">Submit</button>\n',
        '<button onClick={() => { if (a) { b() } }} aria-label="Confirm">Submit</button>\n',
        [(1, 'aria-label "Confirm"'), (1, 'button label "Submit"')],
    ),
    (
        "a button passed as a JSX prop is read",
        "<Dialog footer={<button>Submit</button>} />\n<List render={() => <button>OK</button>} />\n",
        "<Dialog footer={<button>Submit</button>} />\n<List render={() => <button>OK</button>} />\n",
        [(1, 'button label "Submit"'), (2, 'button label "OK"')],
    ),
    (
        "a commented-out button in a JSX prop is not",
        "<Dialog footer={/* <button>Submit</button> */ null} />\n",
        "<Dialog footer={" + B("/* <button>Submit</button> */") + " null} />\n",
        [],
    ),
    (
        "a closed leading comment hides nothing after it",
        "/* disabled */ <button>Submit</button>\n",
        B("/* disabled */") + " <button>Submit</button>\n",
        [(1, 'button label "Submit"')],
    ),
    (
        "a commented-out gradient before live markup is not a finding",
        '<!-- <div class="bg-gradient-to-r"> --> <button>OK</button>\n',
        B('<!-- <div class="bg-gradient-to-r"> -->') + " <button>OK</button>\n",
        [(1, 'button label "OK"')],
    ),
    (
        "an unclosed tag still leaves every later button recorded",
        "<List empty={<p>Don't</p>} />\n<button>Submit</button>\n<button>OK</button>\n",
        "<List empty={<p>Don't</p>} />\n<button>Submit</button>\n<button>OK</button>\n",
        [(2, 'button label "Submit"'), (3, 'button label "OK"')],
    ),
    (
        "a brace in a regex literal is not an expression brace",
        "<button onClick={() => /\\{/.test(x)}>Submit</button>\n<button>OK</button>\n",
        "<button onClick={() => /\\{/.test(x)}>Submit</button>\n<button>OK</button>\n",
        [(1, 'button label "Submit"'), (2, 'button label "OK"')],
    ),
    (
        "a / in a regex class does not close it, nor does an escaped one",
        "<button onClick={() => /[/{]/.test(x) || /\\/{/.test(y)}>Submit</button>\n",
        "<button onClick={() => /[/{]/.test(x) || /\\/{/.test(y)}>Submit</button>\n",
        [(1, 'button label "Submit"')],
    ),
    (
        "division is not a regex: a comment after it is still masked",
        "<B onClick={() => { x = a / b; /* <button>Submit</button> */ }} />\n<button>OK</button>\n",
        "<B onClick={() => { x = a / b; " + B("/* <button>Submit</button> */") + " }} />\n<button>OK</button>\n",
        [(2, 'button label "OK"')],
    ),
    (
        "a regex literal that never closes on its line is division, and its braces count",
        "<B sx={{ w: (/ 2), h: { a: 1 } }} />\n<button>OK</button>\n",
        "<B sx={{ w: (/ 2), h: { a: 1 } }} />\n<button>OK</button>\n",
        [(2, 'button label "OK"')],
    ),
    (
        "a comment opener in a regex literal in text masks nothing",
        "s = s.replace(/<!--/g, '');\nconst F = () => <button>Submit</button>;\n",
        "s = s.replace(/<!--/g, '');\nconst F = () => <button>Submit</button>;\n",
        [(2, 'button label "Submit"')],
    ),
    (
        "a regex literal in text, then a button on the same line",
        "x = /<!--/; <button>Submit</button>\n",
        "x = /<!--/; <button>Submit</button>\n",
        [(1, 'button label "Submit"')],
    ),
    (
        "a slash in prose after a digit is not a regex",
        "<p>5/month <!-- <button>OK</button> --></p> <button>Submit</button>\n",
        "<p>5/month " + B("<!-- <button>OK</button> -->") + "</p> <button>Submit</button>\n",
        [(1, 'button label "Submit"')],
    ),
    (
        "blank lines are left alone",
        " \n" * 3 + "\t\n<button>Submit</button>\n",
        " \n" * 3 + "\t\n<button>Submit</button>\n",
        [(5, 'button label "Submit"')],
    ),
]


def test_web_comment_masking_table() -> None:
    scan_web = load_script("scan_web")
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "Case.tsx"
        for name, source, expected, expected_hits in WEB_MASKING_CASES:
            masked = scan_web.mask_markup_comments(source)
            assert masked == expected, f"{name}: masked {masked!r}, expected {expected!r}"
            assert len(masked) == len(source), name
            newlines = [i for i, char in enumerate(source) if char == "\n"]
            assert newlines == [i for i, char in enumerate(masked) if char == "\n"], name
            page.write_text(source, encoding="utf-8")
            hits = sorted((f["line"], f["evidence"]) for f in scan_web.scan_file(page) if f["rule"] == "copy-05")
            assert hits == sorted(expected_hits), f"{name}: {hits}"


# (context, file suffix, source, expected sorted (rule, line) findings): the dialect table of
# scan_web.mask_markup_comments, end to end through scan_file. Each context masks its own comment forms
# only; a marker of another dialect is inert in it. Every rule of the table fails one of these rows
# when it is removed.
GRADIENT = ".g { background: linear-gradient(red, blue); }"
EYEBROW = ".e { text-transform: uppercase; letter-spacing: 1px; }"
WEB_DIALECT_CASES = [
    # Script code (.js/.ts/.jsx/.tsx, <script> bodies, Astro frontmatter).
    ("script: a trailing // after code is a comment", ".tsx",
     "foo(); // strip <!-- Submit\nexport const F = () => <button>Submit</button>;\n", [("copy-05", 2)]),
    ("script: a mid-line /* after code is a comment", ".tsx",
     "foo(); /* note\n * <!-- old\n */\nexport const F = () => <button>Submit</button>;\n", [("copy-05", 4)]),
    ("script: a /* right after a name is a comment too", ".tsx",
     "const a = b/*c <!-- */;\nconst F = () => <button>Submit</button>;\n", [("copy-05", 2)]),
    ("script: a mid-line /* in JSX text is text", ".tsx",
     "const F = () => <p>a /* b <!-- c */ <button>Submit</button></p>;\n", []),
    ("script: a // right after a URL scheme is not a comment", ".tsx",
     "x = y ?? https://a; <button>Submit</button>\n", [("copy-05", 1)]),
    ("script: a comparison is code, so a // after it is a comment", ".tsx",
     "if (a <b) { // <!-- x\n}\n<button>Submit</button>\n", [("copy-05", 3)]),
    ("script: a type argument is code, so a // after it is a comment", ".tsx",
     'const [s, set] = useState<string>(""); // <!-- x\nconst F = () => <button>Submit</button>;\n', [("copy-05", 2)]),
    ("script: a self-closing element leaves JSX text closed", ".tsx",
     "const F = () => <Icon />; // <!-- x\nconst G = () => <button>Submit</button>;\n", [("copy-05", 2)]),
    ("script: a void element leaves JSX text closed", ".jsx",
     "const F = () => <input>; // <!-- x\nconst G = () => <button>Submit</button>;\n", [("copy-05", 2)]),
    ("script: a closing tag ends JSX text", ".tsx",
     "const F = () => <p>x</p>; // <!-- y\nconst G = () => <button>Submit</button>;\n", [("copy-05", 2)]),
    ("script: a fragment opens and closes JSX text", ".tsx",
     "const F = () => <><p>x</p></>; // <!-- y\nconst G = () => <button>Submit</button>;\n", [("copy-05", 2)]),
    ("script: a fragment's children are JSX text", ".tsx",
     "const F = () => <>a // b <button>Submit</button></>;\n", [("copy-05", 1)]),
    ("script: a mid-line // in JSX text is text", ".tsx",
     "const F = () => <p>a // b <button>Submit</button></p>;\n", [("copy-05", 1)]),
    ("script: a comment before a string does not stop it being one", ".tsx",
     'const a = /* c */ "<!--";\nconst F = () => <button>Submit</button>;\n', [("copy-05", 2)]),
    ("script: comments inside a styled-components template are masked", ".tsx",
     "const H = styled.div`\n  /* background: linear-gradient(red, blue); */\n  /*\n   * animation: pulse 1s infinite;\n"
     "   */\n  // background-image: linear-gradient(red, blue);\n  " + GRADIENT + "\n`;\n", [("visual-02", 7)]),
    ("script: an HTML comment inside an innerHTML template is masked", ".tsx",
     'el.innerHTML = `\n  <!-- <div class="bg-gradient-to-r"><button>Submit</button></div> -->\n  <button>OK</button>\n`;\n',
     [("copy-05", 3)]),
    ("script: comments in a template inside an attribute expression are masked", ".tsx",
     "const X = () => <div css={css`\n  /* background: linear-gradient(red, blue); */\n  " + GRADIENT + "\n`}>x</div>;\n",
     [("visual-02", 3)]),
    ("script: an unclosed opener in a template is text", ".tsx",
     "const a = `/* <!--`; const F = () => <button>Submit</button>;\nx = `\n  // a\n  url(//cdn) " + GRADIENT + "\n`;\n",
     [("copy-05", 1), ("visual-02", 4)]),
    ("script: a .ts type assertion opens no element", ".ts",
     'const el = <HTMLInputElement>document.getElementById("q"); // <!-- old\nel.innerHTML = "<button>Submit</button>";\n',
     [("copy-05", 2)]),
    ("script: a <style> element's body is CSS", ".tsx",
     'const F = () => <div><style>{".a { color: red } /* <!-- */"}</style><button>Submit</button></div>;\n',
     [("copy-05", 1)]),
    ("script: a <style> element keeps JSX depth balanced", ".tsx",
     "const F = () => <div><style>{css}</style></div>; // <!-- x\nconst G = () => <button>Submit</button>;\n",
     [("copy-05", 2)]),
    ("script: a <style> with no closing tag is not spliced to the end", ".tsx",
     "const F = () => <style>\n<button>Submit</button>\n", [("copy-05", 2)]),
    ("markup: a <style> with no closing tag runs to the end, as in HTML", ".html",
     "<style>\n<button>Submit</button>\n", []),
    ("markup: a <script> inside a template script is a plain tag", ".html",
     '<script type="text/x-template">\n<script>\n// <button>Submit</button>\n</script>\n', [("copy-05", 3)]),
    # Markup (.html/.htm/.vue/.svelte/.astro top level).
    ("markup: /* in text is text, so the button in it is live", ".html",
     "/* <button>Submit</button> */\n", [("copy-05", 1)]),
    ("markup: a quote in text opens no string, so <!-- in it is a comment", ".html",
     '<p>x = "<!--</p>\n<button>Submit</button>\n-->"\n', []),
    ("markup: a // in text is text", ".html",
     "<p>\n// <button>Submit</button>\n</p>\n", [("copy-05", 2)]),
    ("markup: an HTML comment hides a button", ".html",
     "<!-- <button>Submit</button> -->\n<button>OK</button>\n", [("copy-05", 2)]),
    ("markup: a CSS comment in <style> holds an inert <!--", ".html",
     "<style>\n.x { color: red; /* <!-- Submit */ }\n" + GRADIENT + "\n</style>\n<button>Submit</button>\n",
     [("copy-05", 5), ("visual-02", 3)]),
    ("markup: a <style> inside an HTML comment is commented out", ".html",
     "<!--\n<style>\n" + GRADIENT + "\n</style>\n-->\n", []),
    ("markup: plain CSS in <style> has no // comments", ".html",
     "<style>\n// note\n" + GRADIENT + "\n</style>\n", [("visual-02", 3)]),
    ("markup: <style lang=scss> has // comments", ".vue",
     '<style lang="scss">\n// ' + EYEBROW + "\n" + GRADIENT + "\n</style>\n<button>Submit</button>\n",
     [("copy-05", 5), ("visual-02", 3)]),
    ("markup: <style lang=less> has // comments too", ".svelte",
     '<style lang="less">\n// ' + GRADIENT + "\n</style>\n", []),
    ("markup: a <script> body is script code", ".html",
     "<script>\nfoo(); // <!-- x\n</script>\n<button>Submit</button>\n", [("copy-05", 4)]),
    ("markup: an unterminated comment in a <script> ends with the script", ".html",
     "<script>\n/* x\n</script>\n<button>Submit</button>\n", [("copy-05", 4)]),
    ("markup: a template <script> is markup", ".html",
     '<script type="text/x-template">\n// <button>Submit</button>\n</script>\n', [("copy-05", 2)]),
    ("markup: a JSON <script> has no comments", ".html",
     '<script type="application/ld+json">\n{"a": "<!--"}\n</script>\n<button>Submit</button>\n', [("copy-05", 4)]),
    ("markup: a JSON <script> is data, not markup", ".html",
     '<script type="application/json">\n{"html": "<button>Submit</button>"}\n</script>\n', []),
    ("markup: Astro frontmatter is script code", ".astro",
     "---\nconst a = 1; // <!-- x\n---\n<button>Submit</button>\n", [("copy-05", 4)]),
    # Stylesheets.
    ("css: a CSS comment holds an inert <!--", ".css",
     ".x { color: red; /* <!-- Submit */ }\n" + GRADIENT + "\n", [("visual-02", 2)]),
    ("css: a universal selector is not a comment line", ".css",
     "* { background: linear-gradient(red, blue); }\n", [("visual-02", 1)]),
    ("css: a * line inside a block comment is commented out", ".css",
     "/*\n * " + GRADIENT + "\n */\n", []),
    ("css: // is not a comment, so a /* after it opens one", ".css",
     "// shared by components/*\n" + GRADIENT + "\n", []),
    ("css: an unquoted url() keeps its /*", ".css",
     ".a { background: url(a/*b.png); }\n" + GRADIENT + "\n", [("visual-02", 2)]),
    ("scss: a // comment hides a rule", ".scss", "// " + EYEBROW + "\n", []),
    ("scss: a /* inside a // comment opens nothing", ".scss",
     "// shared by components/*\n" + GRADIENT + "\n", [("visual-02", 2)]),
    ("scss: a // in a string is text", ".scss",
     '.q { content: "//"; }\n' + GRADIENT + "\n", [("visual-02", 2)]),
    ("scss: an unquoted url() keeps its //", ".scss",
     ".a { background: url(//cdn.example/a.png); }\n" + GRADIENT + "\n", [("visual-02", 2)]),
    ("less: a // comment hides a rule", ".less", "// " + GRADIENT + "\n", []),
    ("sass: a /* comment ends where the indentation does", ".sass",
     "/* note\n   still the comment .x\n.g\n  background: linear-gradient(red, blue)\n", [("visual-02", 4)]),
    ("sass: a closed /* comment ends at its */", ".sass",
     "/* note */ .g\n  background: linear-gradient(red, blue)\n", [("visual-02", 2)]),
]


def test_web_dialect_table() -> None:
    scan_web = load_script("scan_web")
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        for name, suffix, source, expected in WEB_DIALECT_CASES:
            page = Path(tmp) / f"case{suffix}"
            page.write_text(source, encoding="utf-8")
            got = sorted((f["rule"], f["line"]) for f in scan_web.scan_file(page))
            if got != sorted(expected):
                failures.append(f"{name}: got {got}, expected {sorted(expected)}")
    assert not failures, "\n".join(failures)


def test_web_comment_masking_is_linear_on_openers() -> None:
    # Pathological inputs: each must finish in bounded time and still mask what it should.
    scan_web = load_script("scan_web")
    cases = {
        "quoted markers in tags": '<button title="<!-- ' * 5000,
        "unterminated HTML comments": "<!-- x\n" * 8000,
        "unterminated block comments": "/* x\n" * 8000,
        "JSX openers before one close": "{/* x " * 8000 + "*/",
        "many blank lines": " \n" * 20000 + "/* <button>Submit</button> */\n",
        "many braces": "{" * 20000,
        "many tag braces": "<a {" * 5000 + "}" * 5000 + "<",
        "unclosed expressions": "<a {x " * 8000,
        "long tag name": "<" + "a" * 8000,
        "button openers": "<button " * 4000,
        "long unterminated comment": "/*" + " <button>Submit</button>\n" * 4000,
        "unclosed style elements": "x = <style>" * 20000,
        "unclosed script elements": "x = <script>" * 5000,
        "trailing comments after code": "foo(); // <!-- x\n" * 8000,
        "blank chunks before tags": "/**/ <a" * 5000,
        "unclosed openers in a template": "x = `" + "/* <!-- " * 30000 + "`",
    }
    markup_cases = {
        "unclosed style elements in markup": "<style>" * 5000,
        "unclosed script elements in markup": "<script>" * 5000,
        "nested scripts in markup": "<script type=text/x-template>" * 3000,
    }
    for name, source in markup_cases.items():
        started = time.monotonic()
        masked = scan_web.mask_markup_comments(source, scan_web.MARKUP)
        elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{name}: masking rescans ({elapsed:.2f}s)"
        assert len(masked) == len(source), name
    for suffix in (".css", ".scss", ".sass"):
        source = "/* x\n" * 4000 + "url(" * 4000 + '"' * 4000 + "//" * 4000
        started = time.monotonic()
        masked = scan_web.mask_css_comments(source, scan_web.STYLE_DIALECTS[suffix])
        elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{suffix} stylesheet masking rescans ({elapsed:.2f}s)"
        assert len(masked) == len(source), suffix
    for name, source in cases.items():
        started = time.monotonic()
        masked = scan_web.mask_markup_comments(source)
        scan_web.button_labels(source)
        elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{name}: comment masking backtracks ({elapsed:.2f}s)"
        assert len(masked) == len(source), name
        assert masked.count("\n") == source.count("\n"), name
    # The results, not only the timings.
    assert scan_web.mask_markup_comments(cases["unterminated block comments"]).strip() == ""
    assert scan_web.mask_markup_comments(cases["long unterminated comment"]).strip() == ""
    assert scan_web.mask_markup_comments(cases["many blank lines"]).strip() == ""
    assert scan_web.mask_markup_comments(cases["long tag name"]) == cases["long tag name"]


def test_css_comments_are_masked_in_both_passes() -> None:
    scan_web = load_script("scan_web")
    with tempfile.TemporaryDirectory() as tmp:
        sheet = Path(tmp) / "styles.css"
        sheet.write_text(
            "/*\n"
            ".hero {\n"
            "  background-image: linear-gradient(red, blue);\n"
            "}\n"
            ".eyebrow { text-transform: uppercase; letter-spacing: 2px; }\n"
            ".s::-webkit-scrollbar { display: none; }\n"
            "*/\n"
            '.quote { content: "/*"; }\n'
            ".live { background: linear-gradient(red, blue); } /* .off { animation: pulse 1s; } */\n"
            ".e { text-transform: uppercase; /* letter-spacing: 2px; */ }\n"
            ".b { text-transform: uppercase; /* } */ letter-spacing: 1px }\n",
            encoding="utf-8",
        )
        sheet_hits = sorted((f["rule"], f["line"]) for f in scan_web.scan_file(sheet))
        page = Path(tmp) / "page.html"
        page.write_text(
            "<!--\n"
            "<style>\n"
            ".e { text-transform: uppercase; letter-spacing: 2px }\n"
            ".s::-webkit-scrollbar { display: none }\n"
            "</style>\n"
            "-->\n"
            "<style>\n"
            ".a { color: red; } /* .g { background: linear-gradient(red, blue) } */\n"
            ".t { text-transform: uppercase; letter-spacing: 1px }\n"
            "</style>\n",
            encoding="utf-8",
        )
        page_hits = sorted((f["rule"], f["line"]) for f in scan_web.scan_file(page))
    # A comment in a style sheet, a style block in an HTML comment and a CSS comment in a <style>
    # element hide what they hold; a `/*` in a CSS string opens nothing, so the live rule is found.
    # A `}` in a comment does not end a block: `.b` keeps its letter-spacing.
    assert sheet_hits == [("copy-07", 11), ("visual-02", 9)], sheet_hits
    assert page_hits == [("copy-07", 9)], page_hits
    # Offsets and newlines are kept, and an unterminated comment runs to the end.
    source = 'a { b: "/*" } /* x\ny */ c\n/* open'
    masked = scan_web.mask_css_comments(source)
    assert masked == 'a { b: "/*" } ' + " " * 4 + "\n" + " " * 4 + " c\n" + " " * 7, repr(masked)


def test_web_submit_input_across_lines() -> None:
    scan_web = load_script("scan_web")
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "form.html"
        page.write_text('<form>\n  <input\n    type="submit"\n    value="OK"\n  >\n</form>\n', encoding="utf-8")
        hits = [(f["line"], f["evidence"]) for f in scan_web.scan_file(page) if f["rule"] == "copy-05"]
    assert hits == [(2, 'input value "OK"')], hits


def test_literal_labels_across_lines() -> None:
    # The call and its literal on different lines report like the one-line form, on the call's line;
    # a call in a comment or a string still does not.
    compose = (
        "Text(\n"
        '    text = "Submit"\n'
        ")\n"
        "Icon(\n"
        "    Icons.Default.Close,\n"
        "    contentDescription =\n"
        '        "OK"\n'
        ")\n"
        "// Text(\n"
        '//     "OK")\n'
        'val s = "Text(\n'
        '"\n'
    )
    assert compose_copy05_hits(compose) == [(1, 'Text("Submit")'), (6, 'contentDescription="OK"')], (
        compose_copy05_hits(compose)
    )
    swift = (
        "Button(\n"
        '    "Submit"\n'
        ") { save() }\n"
        "Button {\n"
        "    save()\n"
        "} label: {\n"
        "    Text(\n"
        '        "OK")\n'
        "}\n"
        "/* Button(\n"
        '   "Submit") */\n'
    )
    assert swift_copy05_hits(swift) == [(1, 'Button("Submit")'), (7, 'Text("OK")')], swift_copy05_hits(swift)


def _segments_oracle(line: str, quotes: str) -> list[str]:
    """The regex segments_in_quotes replaced: correct, but it restarted at every escaped quote."""
    quote_class = re.escape(quotes)
    pattern = re.compile(rf"([{quote_class}])((?:\\.|(?!\1)[^\\])*)\1")
    return [m.group(2) for m in pattern.finditer(line)]


def test_quote_extraction_is_one_pass() -> None:
    common = load_common()
    rnd = random.Random(20270102)
    for _ in range(20000):
        line = "".join(rnd.choice("\"'`\\ab") for _ in range(rnd.randint(0, 16)))
        for quotes in ("\"'`", '"'):
            expected = _segments_oracle(line, quotes)
            assert common.segments_in_quotes(line, quotes) == expected, (line, quotes, expected)
    # An apostrophe with no partner opens nothing; the string after it is still read.
    assert common.segments_in_quotes("it's \"Submit\"") == ["Submit"]
    # A quote with no partner followed by escaped quotes: the regex rescanned the rest of the line
    # from each of them (2.4 s at 16 KB). Bounded from 16 to 64 KB.
    for size in (16_000, 32_000, 64_000):
        line = "x = `" + '\\"' * (size // 2)
        started = time.monotonic()
        assert common.segments_in_quotes(line) == []
        elapsed = time.monotonic() - started
        assert elapsed < 0.5, f"quote extraction is superlinear: {elapsed:.2f}s at {size} bytes"


def test_swift_argument_braces_are_linear() -> None:
    # Braces inside the action closure are not argument boundaries, so no prefix is searched for them.
    source = 'Button(action: { ' + "if true {}; " * 10000 + '}, label: { Text("Submit") })\n'
    started = time.monotonic()
    hits = swift_copy05_hits(source)
    elapsed = time.monotonic() - started
    assert elapsed < 1.0, f"swift label tracking is quadratic ({elapsed:.2f}s)"
    assert hits == [(1, 'Text("Submit")')], hits


def test_layout_shift_reports_the_largest_session_window() -> None:
    # watchLayoutShift under a fake PerformanceObserver: the browser's own CLS timing is not needed.
    script = r"""
globalThis.window = globalThis;
let callback = null;
class FakeObserver {
  constructor(cb) { callback = cb; }
  observe() {}
  disconnect() {}
}
FakeObserver.supportedEntryTypes = ["layout-shift"];
globalThis.PerformanceObserver = FakeObserver;
require(process.argv[1]);
const audit = globalThis.__uiAudit;
const cases = JSON.parse(process.argv[2]);
(async () => {
  const out = [];
  for (const shifts of cases) {
    const pending = audit.watchLayoutShift(5);
    callback({ getEntries: () => shifts.map(([startTime, value, input]) => ({ startTime, value, hadRecentInput: !!input })) });
    out.push((await pending).cls);
  }
  console.log(JSON.stringify(out));
})();
"""
    cases = [
        ([[100, 0.1], [2100, 0.1]], 0.1),  # a 2 s gap: two windows, the largest is 0.1 (the sum was 0.2)
        ([[100, 0.1], [900, 0.1]], 0.2),  # under 1 s apart: one window
        ([[0, 0.1], [900, 0.1], [1800, 0.1], [2700, 0.1], [3600, 0.1], [4500, 0.1], [5400, 0.1]], 0.6),  # 5 s cap
        ([[100, 0.05], [2000, 0.2], [2500, 0.1], [4000, 0.3]], 0.3),  # the largest window, not the last
        ([[100, 0.1, True], [200, 0.05]], 0.05),  # a shift after input is not counted
        ([], 0),
    ]
    proc = run_cmd([_node(), "-e", script, str(SCRIPTS / "audit_browser.js"), json.dumps([c for c, _ in cases])])
    assert proc.returncode == 0, proc.stderr
    got = json.loads(proc.stdout)
    assert got == [expected for _, expected in cases], got


def test_layout_shift_drains_late_records() -> None:
    # A shift queued after the last observer callback is only reachable through takeRecords(), and
    # disconnect() drops it, as in the browser: the watch must read it first, through the same filter.
    script = r"""
globalThis.window = globalThis;
let callback = null;
let queue = [];
class FakeObserver {
  constructor(cb) { callback = cb; }
  observe() {}
  takeRecords() { const out = queue; queue = []; return out; }
  disconnect() { queue = []; }
}
FakeObserver.supportedEntryTypes = ["layout-shift"];
globalThis.PerformanceObserver = FakeObserver;
require(process.argv[1]);
const audit = globalThis.__uiAudit;
const cases = JSON.parse(process.argv[2]);
const entry = ([startTime, value, input]) => ({ startTime, value, hadRecentInput: !!input });
(async () => {
  const out = [];
  for (const [delivered, late] of cases) {
    const pending = audit.watchLayoutShift(5);
    callback({ getEntries: () => delivered.map(entry) });
    queue = late.map(entry);
    const result = await pending;
    out.push([result.cls, result.entries.length]);
  }
  console.log(JSON.stringify(out));
})();
"""
    cases = [
        (([[100, 0.1]], [[300, 0.2]]), [0.3, 2]),  # the late shift joins the window
        (([], [[300, 0.25]]), [0.25, 1]),  # only a late shift
        (([[100, 0.1]], [[300, 0.2, True]]), [0.1, 1]),  # a late shift after input is still filtered out
        (([[100, 0.1]], []), [0.1, 1]),
    ]
    proc = run_cmd([_node(), "-e", script, str(SCRIPTS / "audit_browser.js"), json.dumps([c for c, _ in cases])])
    assert proc.returncode == 0, proc.stderr
    got = json.loads(proc.stdout)
    assert got == [expected for _, expected in cases], got


def test_browser_selector_reads_the_id_attribute() -> None:
    # A form's named controls shadow its members: `<input name="id">` makes form.id the input element,
    # so a selector built from it named `[object HTMLInputElement]`, not the form. Controls named after
    # what the audit reads on the way (tagName, getAttribute, parentElement, children) must not stop
    # it, and one that shadows a member it cannot route around (matches) skips only that element.
    chrome = find_chrome()
    if not chrome:
        raise SkipTest("headless Chrome not found; set CHROME_BIN to run browser tests")
    box = "width:40px;height:20px;background-image:linear-gradient(red,blue)"
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "forms.html"
        page.write_text(
            "<!doctype html><html><body>"
            f'<form id="invoice" style="{box}"><input name="id"></form>'
            f'<section class="shell"><form class="plain" style="{box}"><input name="id"><input name="name">'
            '<input name="tagName"><input name="getAttribute"><input name="parentElement"><input name="children">'
            f'<div class="inner" style="{box}"></div></form></section>'
            f'<form class="odd" style="{box}"><input name="matches"></form>'
            f'<div class="after" style="{box}"></div>'
            "</body></html>",
            encoding="utf-8",
        )
        report = run_browser_audit(chrome, str(page))
    selectors = sorted(f["selector"] for f in report["findings"] if f["rule"] == "visual-02")
    assert selectors[:2] == ["#invoice", "body > div.after"], selectors
    assert "body > section.shell > form.plain" in selectors, selectors
    assert "body > section.shell > form.plain > div.inner" in selectors, selectors
    facts = report["facts"]
    assert facts["skippedElements"] == ["body > form.odd:nth-of-type(2)"] and facts["skippedElementCount"] == 1, facts
    assert all("[object" not in sel for sel in selectors + facts["skippedElements"]), (selectors, facts)


PIXEL = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"


def test_browser_aspect_ratio_and_rtl_alignment() -> None:
    chrome = find_chrome()
    if not chrome:
        raise SkipTest("headless Chrome not found; set CHROME_BIN to run browser tests")
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "ratio.html"
        cell = "<td class='{cls}'>{n}</td>"
        rows = "".join(
            "<tr>" + cell.format(cls="start", n=f"1,20{i}.50") + cell.format(cls="end", n=f"3.0{i}") + "</tr>"
            for i in range(4)
        )
        page.write_text(
            "<!doctype html><html><head><style>"
            "img{display:block;width:40px} .css-auto{aspect-ratio:auto} .css-both{aspect-ratio:auto 16 / 9}"
            " td{font-variant-numeric:tabular-nums} td.start{text-align:start} td.end{text-align:end}"
            "</style></head><body>"
            + "".join(
                f'<img id="{name}" {attrs} src="{PIXEL}" alt="">'
                for name, attrs in (
                    ("inline-auto", 'style="aspect-ratio:auto"'),
                    ("inline-both", 'style="aspect-ratio:auto 16 / 9"'),
                    ("css-auto", 'class="css-auto"'),
                    ("css-both", 'class="css-both"'),
                    ("inline-ratio", 'style="aspect-ratio:4/3"'),
                )
            )
            + f'<table dir="rtl"><thead><tr><th>A</th><th>B</th></tr></thead><tbody>{rows}</tbody></table>'
            "</body></html>",
            encoding="utf-8",
        )
        report = run_browser_audit(chrome, str(page))
    assert_browser_findings_match_summary(report, "ratio page")
    missing = sorted(f["selector"] for f in report["findings"] if f["rule"] == "layout-10")
    # `auto` alone reserves nothing, inline or in a stylesheet; a ratio does, with or without `auto`.
    assert missing == ["#css-auto", "#inline-auto"], missing
    # In a right-to-left table, `start` is the right edge and `end` the left one: only column 1 is reported.
    numeric = [f["evidence"] for f in report["findings"] if f["rule"] == "layout-12"]
    assert len(numeric) == 1 and numeric[0].startswith("numeric column 1:"), numeric


# Appended to a fixture: once the harness writes its report, every finding's selector is resolved in
# the page, and `resolved` (selector -> [match count, data-k of the first match]) joins the report.
RESOLVE_SELECTORS_SCRIPT = (
    "<script>new MutationObserver(function(_, obs){"
    "var pre=document.getElementById('__ui_audit_result__');if(!pre)return;obs.disconnect();"
    "var raw=pre.textContent.replace('AUDIT_JSON_START','').replace('AUDIT_JSON_END','');"
    "var report=JSON.parse(raw);report.resolved={};"
    "report.findings.forEach(function(f){var all=document.querySelectorAll(f.selector);"
    "report.resolved[f.selector]=[all.length,all.length?all[0].getAttribute('data-k'):null];});"
    "pre.textContent='AUDIT_JSON_START'+JSON.stringify(report)+'AUDIT_JSON_END';"
    "}).observe(document.documentElement,{childList:true,subtree:true});</script>"
)


def test_browser_svg_selector_and_sized_media() -> None:
    chrome = find_chrome()
    if not chrome:
        raise SkipTest("headless Chrome not found; set CHROME_BIN to run browser tests")
    box = "width:40px;height:20px;background-image:linear-gradient(red,blue)"
    media = (
        # (data-k, attributes): which of them reserve both dimensions before the image loads.
        ("inline-both", 'style="display:block;width:40px;height:20px"'),
        ("sheet-both", 'class="sized"'),
        ("calc-both", 'style="display:block;width:calc(10px + 1em);height:2em"'),
        ("attr-width-css-height", 'width="40" style="display:block;height:20px"'),
        ("inline-width-only", 'style="display:block;width:40px"'),
        ("sheet-height-only", 'class="tall"'),
        ("auto-both", 'style="display:block;width:auto;height:auto"'),
        ("percent-height", 'style="display:block;width:40px;height:50%"'),
    )
    def page_with(prelude: str) -> str:
        return (
            "<!doctype html><html><head><style>"
            ".sized{display:block;width:40px;height:20px} .tall{display:block;height:20px}"
            f"</style>{prelude}</head><body>"
            '<svg width="200" height="100"><foreignObject width="200" height="100">'
            f'<div data-k="fo-div" style="{box}"></div></foreignObject></svg>'
            + "".join(f'<img data-k="{k}" {attrs} src="{PIXEL}" alt="">' for k, attrs in media)
            + RESOLVE_SELECTORS_SCRIPT
            + "</body></html>"
        )

    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "svg-media.html"
        page.write_text(page_with(""), encoding="utf-8")
        report = run_browser_audit(chrome, str(page))
        # Without computedStyleMap (an older engine, a mock DOM) only the inline declarations are read.
        page.write_text(page_with("<script>delete Element.prototype.computedStyleMap;</script>"), encoding="utf-8")
        fallback = run_browser_audit(chrome, str(page))
    fallback_flagged = sorted(
        fallback["resolved"][f["selector"]][1] for f in fallback["findings"] if f["rule"] == "layout-10"
    )
    assert fallback_flagged == [
        "auto-both", "inline-width-only", "percent-height", "sheet-both", "sheet-height-only"
    ], fallback_flagged
    assert_browser_findings_match_summary(report, "svg/media page")
    resolved = report["resolved"]
    # SVG type selectors are case-sensitive: `foreignObject` keeps its case, and the selector finds
    # the element the finding is about.
    gradient = [f["selector"] for f in report["findings"] if f["rule"] == "visual-02"]
    assert gradient == ["body > svg > foreignObject > div"], gradient
    assert resolved[gradient[0]] == [1, "fo-div"], resolved
    # Every reported selector resolves to exactly one element.
    assert all(count == 1 for count, _ in resolved.values()), resolved
    flagged = sorted(resolved[f["selector"]][1] for f in report["findings"] if f["rule"] == "layout-10")
    # Both dimensions fixed by CSS (inline, stylesheet, calc) or attribute plus CSS: space is reserved.
    # One fixed dimension, `auto`, or a percentage height of an auto-height parent: it is not.
    assert flagged == ["auto-both", "inline-width-only", "percent-height", "sheet-height-only"], flagged


def test_browser_scrollbar_zero_dimension() -> None:
    chrome = find_chrome()
    if not chrome:
        raise SkipTest("headless Chrome not found; set CHROME_BIN to run browser tests")
    report = run_browser_audit(chrome, "browser-scrollbar.html")
    hidden = sorted(f["selector"] for f in report["findings"] if f["rule"] == "behavior-09")
    # 0.5em, 0.75rem and max-width: 0 leave the bar visible; 0px, 0, 0.0 and display:none hide it.
    # Hiding a part (-button, -thumb) leaves the bar; a pseudo-class on the whole bar still counts.
    assert hidden == [
        ".hidden-axis::-webkit-scrollbar:horizontal",
        ".hidden-bare::-webkit-scrollbar",
        ".hidden-decimal::-webkit-scrollbar",
        ".hidden-display::-webkit-scrollbar",
        ".hidden-px::-webkit-scrollbar",
    ], hidden


def swift_copy05_hits(source: str) -> list[tuple[int, str]]:
    with tempfile.TemporaryDirectory() as tmp:
        screen = Path(tmp) / "Screen.swift"
        screen.write_text(source, encoding="utf-8")
        _, payload = scan_target("scan_swiftui.py", screen)
    return sorted((f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05")


def test_compose_commented_out_labels_are_not_candidates() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        screen = Path(tmp) / "Screen.kt"
        screen.write_text(
            'val a = 1 // Text("OK")\n'
            'Button(onClick = {}) { Text(text = "Submit") } // Text("OK")\n'
            "val c = '\"'; Text(\"Submit\")\n"
            "/*\n"
            'Text("OK")\n'
            "*/\n",
            encoding="utf-8",
        )
        _, payload = scan_target("scan_compose_ui.py", screen)
    hits = sorted((f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05")
    # The char literal '"' does not open a string, so the Text after it is still a candidate.
    assert hits == [(2, 'Text("Submit")'), (3, 'Text("Submit")')], hits


def test_swift_named_label_closures_in_argument_list() -> None:
    # `label:` and `title:` closures inside the call's own argument list are labels.
    button = 'Button(action: { save() }, label: { Text("Submit") })\n'
    assert swift_copy05_hits(button) == [(1, 'Text("Submit")')], swift_copy05_hits(button)
    label = 'Label(title: { Text("Submit") }, icon: { Image(systemName: "xmark") })\n'
    assert swift_copy05_hits(label) == [(1, 'Text("Submit")')], swift_copy05_hits(label)
    multi = (
        "Button(\n"
        "    action: { save() },\n"
        "    label: {\n"
        '        Text("Submit")\n'
        "    }\n"
        ")\n"
    )
    assert swift_copy05_hits(multi) == [(4, 'Text("Submit")')], swift_copy05_hits(multi)
    # The action closure is not a label, and a sibling Text after the call is not either.
    action = 'Button(action: { Text("Submit") }, label: { Text("OK") })\nText("Submit")\n'
    assert swift_copy05_hits(action) == [(1, 'Text("OK")')], swift_copy05_hits(action)


def test_swift_comments_do_not_move_label_braces() -> None:
    # Braces and // inside a comment, and // inside a string, do not count.
    commented = (
        "VStack {\n"
        "    Button {\n"
        '        save(url: "https://example.com") // }\n'
        '        log("}")\n'
        "    } label: {\n"
        '        Text("Submit")\n'
        "    }\n"
        '    Text("Submit")\n'
        "}\n"
    )
    # The unbalanced brace in the string and the one in the comment both stay out of the count.
    assert swift_copy05_hits(commented) == [(6, 'Text("Submit")')], swift_copy05_hits(commented)
    # A brace inside a block comment on the label's action line keeps the label open across lines.
    block = (
        "Button {\n"
        "    save() /* a\n"
        "    } */\n"
        "} label: {\n"
        '    Text("Submit")\n'
        "}\n"
    )
    assert swift_copy05_hits(block) == [(5, 'Text("Submit")')], swift_copy05_hits(block)
    # A `{` inside a comment must not open a label that then swallows the sibling Text.
    opened = (
        "VStack {\n"
        "    Button { // {\n"
        "        save()\n"
        "    }\n"
        '    Text("Submit")\n'
        "}\n"
    )
    assert swift_copy05_hits(opened) == [], swift_copy05_hits(opened)


def test_swift_label_depth_is_taken_at_the_button_token() -> None:
    # The Button opens inside VStack on the same line, so its label ends with the Button, not VStack.
    multi = (
        "VStack { Button {\n"
        "    save()\n"
        "} label: {\n"
        '    Text("Submit")\n'
        "}\n"
        '    Text("Submit")\n'
        "}\n"
    )
    assert swift_copy05_hits(multi) == [(4, 'Text("Submit")')], swift_copy05_hits(multi)
    # A sibling Text after the label on the same line is not a label.
    one_line = 'VStack { Button { save() } label: { Text("Submit") }  Text("OK") }\n'
    assert swift_copy05_hits(one_line) == [(1, 'Text("Submit")')], swift_copy05_hits(one_line)


def test_swift_label_call_does_not_leak_into_siblings() -> None:
    # Label("Save", systemImage:) has no braces; the Text after it is a sibling, not a label.
    source = (
        "VStack {\n"
        '    Label("Save", systemImage: "square.and.arrow.down")\n'
        '    Text("Submit")\n'
        "}\n"
    )
    assert swift_copy05_hits(source) == [], swift_copy05_hits(source)
    # A later brace that is not the Label's trailing closure does not turn the sibling into a label.
    later = (
        "VStack {\n"
        '    Label("Save", systemImage: "square.and.arrow.down")\n'
        "    Section {\n"
        '        Text("Submit")\n'
        "    }\n"
        "}\n"
    )
    assert swift_copy05_hits(later) == [], swift_copy05_hits(later)


def compose_copy05_hits(source: str) -> list[tuple[int, str]]:
    with tempfile.TemporaryDirectory() as tmp:
        screen = Path(tmp) / "Screen.kt"
        screen.write_text(source, encoding="utf-8")
        _, payload = scan_target("scan_compose_ui.py", screen)
    return sorted((f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05")


# (language, name, source lines, expected masked lines) for _common.CodeMasker, shared by the Kotlin
# and Swift scanners. Each row pins one invariant of its docstring.
CODE_MASKING_CASES = [
    ("kotlin", "nested block comment stays masked to its own close",
     ["/* outer", "/* inner */", 'Text("Submit")', "*/", 'Text("OK")'],
     ["        ", "           ", "              ", "  ", "Text(    )"]),
    ("swift", "nested block comment stays masked to its own close",
     ['/* a /* b */ Button("Submit") {} */ x'],
     [" " * len('/* a /* b */ Button("Submit") {} */ ') + "x"]),
    ("kotlin", "a raw-string quote inside a nested comment opens nothing",
     ['/* a /* b */ """ */', 'Text("OK")'],
     ["                   ", "Text(    )"]),
    ("kotlin", "a string inside interpolation does not end the outer string",
     ['val s = "${format("/*")}"; Text("OK")'],
     ["val s =                  ; Text(    )"]),
    ("kotlin", "braces inside interpolation are counted",
     ['val s = "${mapOf(1 to "}").size}" + x'],
     ["val s =                           + x"]),
    ("kotlin", "an escaped dollar is not interpolation",
     ['val s = "\\${"; Text("OK")'],
     ["val s =      ; Text(    )"]),
    ("kotlin", "interpolation inside a raw string, a brace in its nested string",
     ['val s = """a ${"}"} b""" + x'],
     ["val s = " + " " * len('"""a ${"}"} b"""') + " + x"]),
    ("kotlin", "a raw string ends at the last quote of its run",
     ['val s = """x""""; Text("OK")'],
     ["val s =         ; Text(    )"]),
    ("swift", "a string inside interpolation does not end the outer string",
     ['let s = "\\(format("/*"))"; Text("OK")'],
     ["let s =                  ; Text(    )"]),
    ("swift", "an escaped backslash before ( is not interpolation",
     ['let s = "\\\\("; Text("OK")'],
     ["let s =      ; Text(    )"]),
    ("swift", "${ is plain text in Swift",
     ['let s = "${"; Text("OK")'],
     ["let s =     ; Text(    )"]),
    ("kotlin", "a one-line string closes at its line end, with what it opened",
     ['val s = "${a', 'Text("OK")'],
     ["val s =     ", "Text(    )"]),
    ("kotlin", "a char literal holding a quote opens no string",
     ["val c = '\"'; Text(\"OK\")"],
     ["val c =    ; Text(    )"]),
]


def test_code_masking_table() -> None:
    common = load_common()
    for language, name, lines, expected in CODE_MASKING_CASES:
        masker = common.CodeMasker(language)
        masked = [masker.mask(line) for line in lines]
        assert masked == expected, f"{language} {name}: masked {masked!r}, expected {expected!r}"
        assert [len(m) for m in masked] == [len(line) for line in lines], f"{language} {name}: lengths"
    # Linear on a long nested comment and a long interpolation chain.
    for language, line in (
        ("kotlin", "/* " * 20000 + "*/ " * 20000),
        ("kotlin", '"${"' * 10000),
        ("swift", '"\\("' * 10000),
    ):
        started = time.monotonic()
        common.CodeMasker(language).mask(line)
        elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{language}: masking is superlinear ({elapsed:.2f}s)"


def test_native_comments_and_interpolation_end_to_end() -> None:
    # Commented-out code stays out; a string with a comment opener in it hides nothing after it.
    nested = '/* outer\n/* inner */\nText("Submit")\n*/\nText("OK")\n'
    assert compose_copy05_hits(nested) == [(5, 'Text("OK")')], compose_copy05_hits(nested)
    swift_nested = '/* outer\n/* inner */\nButton("Submit") {}\n*/\nButton("OK") {}\n'
    assert swift_copy05_hits(swift_nested) == [(5, 'Button("OK")')], swift_copy05_hits(swift_nested)
    interp = 'val s = "${format("/*")}"\nText("Submit")\n'
    assert compose_copy05_hits(interp) == [(2, 'Text("Submit")')], compose_copy05_hits(interp)
    swift_interp = 'let s = "\\(format("/*"))"\nButton("Submit") {}\n'
    assert swift_copy05_hits(swift_interp) == [(2, 'Button("Submit")')], swift_copy05_hits(swift_interp)
    # A closed leading comment hides nothing after it, and its own text is never a finding.
    assert compose_copy05_hits('/* disabled */ Text("Submit")\n') == [(1, 'Text("Submit")')]
    assert swift_copy05_hits('/* disabled */ Button("Submit") {}\n') == [(1, 'Button("Submit")')]
    with tempfile.TemporaryDirectory() as tmp:
        kt = Path(tmp) / "A.kt"
        kt.write_text('/* Icons.AutoAwesome Brush.linearGradient( */ Text("x")\n', encoding="utf-8")
        swift = Path(tmp) / "A.swift"
        swift.write_text('/* LinearGradient( .repeatForever( */ Text("x")\n', encoding="utf-8")
        for target in (kt, swift):
            scanner = "scan_compose_ui.py" if target.suffix == ".kt" else "scan_swiftui.py"
            _, payload = scan_target(scanner, target)
            assert payload["summary"]["total"] == 0, payload["findings"]
        web = Path(tmp) / "A.tsx"
        web.write_text(
            '<!-- <div className="bg-gradient-to-r animate-pulse"> --> <p>x</p>\n'
            '/* off */ <div className="bg-gradient-to-r">x</div>\n',
            encoding="utf-8",
        )
        _, payload = scan_target("scan_web.py", web)
        lines = sorted((f["rule"], f["line"]) for f in payload["findings"])
        assert lines == [("visual-02", 2)], lines


# (name, source, expected copy-05 hits) for the Swift label tracker.
SWIFT_LABEL_CASES = [
    ("a Text in the action closure is not the label",
     'Button {\n    let _ = Text("Submit")\n} label: {\n    Text("OK")\n}\n', [(4, 'Text("OK")')]),
    ("Button(role:) keeps its action closure out of the label",
     'Button(role: .destructive) {\n    let _ = Text("Submit")\n} label: {\n    Text("OK")\n}\n', [(4, 'Text("OK")')]),
    ("label: on the line after the action closure",
     'Button {\n    save()\n}\nlabel: {\n    Text("Submit")\n}\n', [(5, 'Text("Submit")')]),
    ("label: and its brace on separate lines",
     'Button {\n    save()\n} label:\n{\n    Text("Submit")\n}\n', [(5, 'Text("Submit")')]),
    ("the trailing closure of Button(action:) is the label",
     'Button(action: save) {\n    Text("Submit")\n}\n', [(2, 'Text("Submit")')]),
    ("the trailing closure of Button(action:) opens on the next line",
     'Button(action: save)\n{\n    Text("Submit")\n}\n', [(3, 'Text("Submit")')]),
    ("the trailing closure of Button(intent:) is the label",
     'Button(intent: SaveIntent()) { Text("Submit") }\n', [(1, 'Text("Submit")')]),
    ("the trailing closure of Button(\"Title\") is the action",
     'Button("Save") {\n    let _ = Text("Submit")\n}\n', []),
    ("a sibling after the action closure is not a label",
     'Button {\n    save()\n}\nText("Submit")\n', []),
    ("a sibling after the trailing label is not a label",
     'VStack {\n    Button(action: save) { Text("OK") }\n    Text("Submit")\n}\n', [(2, 'Text("OK")')]),
    ("Label's first trailing closure is its title",
     'Label {\n    Text("Submit")\n} icon: {\n    Image(systemName: "xmark")\n}\n', [(2, 'Text("Submit")')]),
]


def test_swift_label_closures_table() -> None:
    for name, source, expected in SWIFT_LABEL_CASES:
        hits = swift_copy05_hits(source)
        assert hits == expected, f"{name}: {hits}"
    # The lookahead across lines stays linear: many closures, each followed by blank lines.
    source = ("Button {\n" + "\n" * 20 + "}\n") * 3000 + 'Button(action: save)\n{ Text("Submit") }\n'
    started = time.monotonic()
    hits = swift_copy05_hits(source)
    elapsed = time.monotonic() - started
    assert elapsed < 3.0, f"swift label lookahead is superlinear ({elapsed:.2f}s)"
    assert hits == [(source.count("\n"), 'Text("Submit")')], hits


# (scanner, file name, adversarial source) for the runtime bound. Each row is a shape that was quadratic
# or worse in one of the scanners' patterns, sized so the old pattern took 3 s or more (most over 10 s),
# or guards a scan added since (button tags, JS strings in text, the Swift label lookahead, brackets).
# Each must scan in well under a second.
_SPAN = '<span class="uppercase tracking-wide">Label</span>'
RUNTIME_BOUND_CASES = [
    ("scan_web.py", "stats.tsx", 'const s = "' + "1," * 16000 + '";\n'),
    ("scan_web.py", "stats-double.tsx", 'const s = "' + "1,," * 11000 + '";\n'),
    ("scan_compose_ui.py", "Stats.kt", 'val s = "' + "1," * 16000 + '"\n'),
    ("scan_swiftui.py", "Stats.swift", 'let s = "' + "1," * 16000 + '"\n'),
    ("scan_web.py", "caps.html", "<div>" + _SPAN * 1000 + "</div>\n"),
    ("scan_web.py", "caps-one-tag.html", '<span class="' + "uppercase tracking-wide " * 2000 + '">x</span>\n'),
    ("scan_web.py", "caps-brackets.html", '<span class="uppercase ' + "tracking-[" * 30000 + '">x</span>\n'),
    ("scan_web.py", "ssr.tsx", "const s = {" + " textTransform: 'uppercase'," * 6000 + "};\n"),
    ("scan_web.py", "scrollbar.css",
     ", ".join(f".list{i}::-webkit-scrollbar" for i in range(6000)) + " { width: 4px; }\n"),
    ("scan_web.py", "unclosed.css", ".a::-webkit-scrollbar " * 6000 + "{ width: 4px;\n"),
    ("scan_web.py", "eyebrow.css", "a " * 20000 + "{ color: red; }\n"),
    ("scan_web.py", "attrs.html", '<input type="submit" ' + "a-" * 16000 + ">\n"),
    ("scan_web.py", "inputs.html", "<input " * 32000 + "\n"),
    ("scan_web.py", "anim.css", ".a { " + "animation: " * 4000 + "}\n"),
    ("scan_web.py", "bg.css", ".a { " + "background: " * 8000 + "}\n"),
    ("scan_web.py", "buttons.tsx", "<button {" * 8000 + "\n"),
    ("scan_web.py", "strings.tsx", 'x = "' * 8000 + "\n"),
    ("scan_web.py", "lucide.html", '<i class="' + "lucide-" * 8000 + '"></i>\n'),
    ("scan_web.py", "brackets.md.html", "<p>" + "[" * 30000 + "</p>\n"),
    ("scan_swiftui.py", "Closures.swift", "Button {\n}\n" * 6000),
    ("scan_swiftui.py", "Shadow.swift", ".shadow(" * 8000 + "\n"),
    ("scan_compose_ui.py", "Icons.kt", "Icons." * 8000 + "\n"),
    ("scan_compose_ui.py", "Painter.kt", "painterResource(" * 8000 + "\n"),
    # An unclosed template before a long run of escaped quotes (escaped JSON in a string).
    ("scan_web.py", "escaped.tsx", "const s = `" + '\\"' * 16000 + "\n"),
    ("scan_compose_ui.py", "Escaped.kt", 'val s = "' + '\\"' * 16000 + "\n"),
    ("scan_swiftui.py", "Escaped.swift", 'let s = "' + '\\"' * 16000 + "\n"),
    # Regex literals that never close, in text and in an attribute expression.
    ("scan_web.py", "regex-text.tsx", "x = (/[" * 8000 + "\n"),
    ("scan_web.py", "regex-expr.tsx", "<a b={" + "(/[" * 8000 + "\n"),
    # CSS comments and strings that never close.
    ("scan_web.py", "open-comment.css", "/*" + " .a { background: linear-gradient(red, blue) }\n" * 2000),
    ("scan_web.py", "open-strings.css", '.a { content: "' * 8000 + "\n"),
    ("scan_web.py", "styles.html", "<style>" * 8000 + "\n"),
    # Call names far from their literals.
    ("scan_compose_ui.py", "Calls.kt", "Text(" * 8000 + "\n"),
    ("scan_swiftui.py", "Calls.swift", "Button(" * 8000 + "\n"),
]


def test_scanners_have_a_runtime_bound() -> None:
    for scanner, name, source in RUNTIME_BOUND_CASES:
        module = load_script(scanner.removesuffix(".py"))
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / name
            target.write_text(source, encoding="utf-8")
            started = time.monotonic()
            module.scan_file(target)
            elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{scanner} {name}: {elapsed:.2f}s on {len(source)} bytes"


def test_bounded_patterns_still_match() -> None:
    common = load_common()
    claims = [
        m.group(0)
        for text in ("10,000+ happy customers", "1,200 five-star reviews", "Trusted by 1,000", "2.5x faster")
        for m in [common.STATS_RE.search(text)]
        if m
    ]
    assert claims == ["10,000+ happy customers", "1,200 five-star reviews", "Trusted by 1,000", "2.5x faster"], claims
    assert common.STATS_RE.search("1," * 16000) is None
    scan_web = load_script("scan_web")
    # One element's classes, in any order and split across cn() arguments, are a candidate;
    # classes of two different elements never combine.
    assert scan_web.tiny_caps('<p className={cn("uppercase tracking-wide", "text-xs")}>x</p>')
    assert scan_web.tiny_caps('<p class="text-[11px] tracking-[0.2em] uppercase">x</p>')
    assert not scan_web.tiny_caps('<p class="uppercase tracking-wide">a</p><p class="text-xs">b</p>')
    assert scan_web.tiny_caps("<p style={{ textTransform: 'uppercase', letterSpacing: 2 }}>x</p>")
    assert not scan_web.tiny_caps(_SPAN * 50)
    with tempfile.TemporaryDirectory() as tmp:
        css = Path(tmp) / "bars.css"
        css.write_text(
            ".a::-webkit-scrollbar, .b::-webkit-scrollbar { width: 0; }\n"
            ".c::-webkit-scrollbar { width: 4px; }\n"
            ".d::-webkit-scrollbar { display: none }\n"
            ".e::-webkit-scrollbar-button { display: none }\n"
            ".f::-webkit-scrollbar-thumb { width: 0; }\n"
            ".g::-webkit-scrollbar:horizontal { height: 0; }\n",
            encoding="utf-8",
        )
        hidden = sorted(f["line"] for f in scan_web.scan_file(css) if f["rule"] == "behavior-09")
    # A scrollbar part (-button, -thumb) hidden leaves the bar on screen; a pseudo-class on it does not.
    assert hidden == [1, 3, 6], hidden
    assert scan_web.ATTR_RE.findall('<input type="submit" value="Go">') == [("type", "submit"), ("value", "Go")]


def _node() -> str:
    node = shutil.which("node")
    if not node:
        raise SkipTest("node not found; the audit_browser.js unit checks need it")
    return node


def _audit_copy_patterns() -> dict[str, tuple[str, str]]:
    source = (SCRIPTS / "audit_browser.js").read_text(encoding="utf-8")
    found = {}
    for rule in ("copy-11", "copy-12", "copy-13", "copy-14"):
        match = re.search(r'pageMatches\(\s*"%s",\s*/(.*?)/([a-z]*)\s*\)' % rule, source, re.S)
        assert match, f"audit_browser.js has no pageMatches for {rule}"
        found[rule] = (match.group(1), match.group(2))
    return found


def test_browser_copy_patterns_match_the_scanners() -> None:
    # The browser audit keeps its own copy of the copy-11..14 expressions; they must not drift.
    common = load_common()
    expected = {
        "copy-11": common.STATS_RE, "copy-12": common.HYPE_RE,
        "copy-13": common.VAGUE_ERROR_RE, "copy-14": common.GREETING_RE,
    }
    for rule, (body, flags) in _audit_copy_patterns().items():
        assert body == expected[rule].pattern, f"{rule}: audit_browser.js differs from _common.py"
        assert flags == "i", (rule, flags)
    # And in the engine that runs them, the bounded copy-11 stays linear and still counts claims.
    body, _ = _audit_copy_patterns()["copy-11"]
    script = (
        "const re = new RegExp(process.argv[1], 'gi');"
        "function count(text) { re.lastIndex = 0; let n = 0, m;"
        "  while ((m = re.exec(text)) !== null) { n++; if (m.index === re.lastIndex) re.lastIndex++; } return n; }"
        "const t0 = performance.now();"
        "const slow = count('1,'.repeat(16000)) + count('1,,'.repeat(11000));"
        "const ms = performance.now() - t0;"
        "console.log(JSON.stringify({ms, slow, claims: count('10,000+ happy customers and 1,200 five-star reviews')}));"
    )
    proc = run_cmd([_node(), "-e", script, body])
    assert proc.returncode == 0, proc.stderr
    result = json.loads(proc.stdout)
    assert result["slow"] == 0 and result["claims"] == 2, result
    assert result["ms"] < 500, f"copy-11 in JS took {result['ms']:.0f} ms on 32 KB"


def test_compose_named_text_argument() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        screen = Path(tmp) / "Screen.kt"
        screen.write_text('Button(onClick = {}) {\n    Text(text = "Submit")\n}\n', encoding="utf-8")
        _, payload = scan_target("scan_compose_ui.py", screen)
    hits = [(f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05"]
    assert hits == [(2, 'Text("Submit")')], hits


def test_swift_button_label_across_lines() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        screen = Path(tmp) / "Screen.swift"
        screen.write_text(
            "Button {\n    save()\n} label: {\n    Text(\"Submit\")\n}\n"
            "VStack {\n    Text(\"Submit\")\n}\n",
            encoding="utf-8",
        )
        _, payload = scan_target("scan_swiftui.py", screen)
    hits = [(f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05"]
    # The label's Text is reported on its own line; the Text outside the Button block is not a label.
    assert hits == [(4, 'Text("Submit")')], hits


def test_validate_kb_checks_skill_links() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        skills = Path(tmp) / "skills"
        dest = skills / "ui-design"
        shutil.copytree(SKILL_ROOT, dest, ignore=shutil.ignore_patterns("__pycache__", "extras"))
        # SKILL.md names the companion folders, so the copy needs them to validate.
        _copy_companions(skills)
        control = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
        assert control.returncode == 0, control.stderr
        skill_md = dest / "SKILL.md"
        skill_md.write_text(
            skill_md.read_text(encoding="utf-8").replace("(references/rules.md)", "(references/missing-rules.md)"),
            encoding="utf-8",
        )
        bad = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
        assert bad.returncode == 1, f"broken SKILL.md link should exit 1, got {bad.returncode}"
        assert "SKILL.md" in bad.stderr and "missing-rules.md" in bad.stderr, bad.stderr


# The sibling folders SKILL.md tells an agent to copy with the skill.
COMPANIONS = ("a11y-audit", "talkback-speak", "device-toggles", "contrast-check")


def _copy_companions(skills: Path) -> None:
    for name in COMPANIONS:
        shutil.copytree(SKILL_ROOT.parent / name, skills / name, ignore=shutil.ignore_patterns("__pycache__"))


def _kb_copy(tmp: str) -> Path:
    """A copy of the skill (and the companion it links to) that validates clean before any mutation."""
    skills = Path(tmp) / "skills"
    dest = skills / "ui-design"
    shutil.copytree(SKILL_ROOT, dest, ignore=shutil.ignore_patterns("__pycache__", "extras"))
    _copy_companions(skills)
    control = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
    assert control.returncode == 0, f"unmutated KB copy must validate: {control.stderr}"
    return dest


def _replace_once(path: Path, old: str, new: str) -> None:
    text = path.read_text(encoding="utf-8")
    assert text.count(old) == 1, f"{path.name}: expected one {old!r}"
    path.write_text(text.replace(old, new), encoding="utf-8")


def _append(path: Path, extra: str) -> None:
    path.write_text(path.read_text(encoding="utf-8") + extra, encoding="utf-8")


def _replace_first(path: Path, old: str, new: str) -> None:
    text = path.read_text(encoding="utf-8")
    assert old in text, f"{path.name}: no {old!r}"
    path.write_text(text.replace(old, new, 1), encoding="utf-8")


def _delete_row(path: Path, prefix: str) -> None:
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    kept = [line for line in lines if not line.startswith(prefix)]
    assert len(kept) == len(lines) - 1, f"{path.name}: expected one row starting {prefix!r}"
    path.write_text("".join(kept), encoding="utf-8")


def _rule_row(dest: Path, rule: str) -> str:
    return next(
        line for line in (dest / "references" / "rules.md").read_text(encoding="utf-8").splitlines()
        if line.startswith(f"| {rule} |")
    )


# (name, mutation of a KB copy, text the error must contain). Each row is a KB defect that a filter
# ahead of the check used to drop unseen; the validator must exit 1 and name it.
KB_NEGATIVE_CASES = [
    *(
        (
            f"committed {suffix} media",
            lambda dest, suffix=suffix: (dest / "references" / f"asset{suffix}").write_bytes(b"x"),
            f"asset{suffix}: media files must not be committed",
        )
        for suffix in (".svg", ".avif", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".mp4", ".webm", ".mov", ".SVG")
    ),
    (
        "malformed ID row inside the canonical table",
        lambda dest: _replace_once(
            dest / "references" / "rules.md",
            _rule_row(dest, "copy-14"),
            _rule_row(dest, "copy-14") + "\n| copy-001 | Extra rule | None | S1-P1-01 | agent |",
        ),
        "invalid rule ID 'copy-001'",
    ),
    (
        "well-formed but unknown rule ID declared by a scanner",
        lambda dest: _replace_once(dest / "scripts" / "scan_web.py", '    "copy-05",\n', '    "copy-05",\n    "copy-99",\n'),
        "scan_web: implements unknown rule copy-99",
    ),
    *(
        (
            f"malformed rule ID {bad!r} declared by a scanner",
            lambda dest, bad=bad: _replace_once(
                dest / "scripts" / "scan_web.py", '    "copy-05",\n', f'    "copy-05",\n    "{bad}",\n'
            ),
            f"scan_web: malformed rule ID {bad!r}",
        )
        for bad in ("copy-999", "copy-1", "Copy-05")
    ),
    (
        "unknown rule ID declared by the browser audit",
        lambda dest: _replace_once(dest / "scripts" / "audit_browser.js", '\n    "copy-05",\n', '\n    "copy-05",\n    "copy-999",\n'),
        "audit_browser: malformed rule ID 'copy-999'",
    ),
    (
        "a Python scanner's commented-out rule is not declared",
        lambda dest: _replace_once(dest / "scripts" / "scan_web.py", '    "copy-05",\n', '    # "copy-05",\n'),
        "rules.md: copy-05 says scan_web checks it, but scan_web does not implement it",
    ),
    (
        "a browser rule commented out with // is not declared",
        lambda dest: _replace_once(dest / "scripts" / "audit_browser.js", '\n    "copy-05",\n', '\n    // "copy-05",\n'),
        "rules.md: copy-05 says audit_browser checks it, but audit_browser does not implement it",
    ),
    (
        "a browser rule commented out with /* */ is not declared",
        lambda dest: _replace_once(dest / "scripts" / "audit_browser.js", '\n    "copy-05",\n', '\n    /* "copy-05", */\n'),
        "rules.md: copy-05 says audit_browser checks it, but audit_browser does not implement it",
    ),
    (
        "a Check cell of `script:` with no checker and no agent",
        lambda dest: _replace_once(dest / "references" / "rules.md", "| GW-04 | agent |", "| GW-04 | script: |"),
        "rules.md: copy-02 has no check path",
    ),
    (
        "a Check cell naming only an unknown checker",
        lambda dest: _replace_once(dest / "references" / "rules.md", "| GW-04 | agent |", "| GW-04 | script: nothing |"),
        "rules.md: copy-02 has no check path",
    ),
    *(
        (
            f"companion folder {name} missing beside the skill",
            lambda dest, name=name: shutil.rmtree(dest.parent / name),
            f"companion folder {name!r} is not installed",
        )
        for name in COMPANIONS
    ),
    (
        "a folder a companion calls is not named in SKILL.md",
        lambda dest: _replace_once(dest / "SKILL.md", "`<skill-dir>/../talkback-speak/`", "`talkback-speak`"),
        "companion 'a11y-audit' calls 'talkback-speak', which SKILL.md does not name",
    ),
    (
        "link fragment with no heading in its target",
        lambda dest: _replace_once(
            dest / "SKILL.md",
            "3. Read [references/rules.md](references/rules.md)",
            "3. Read [references/rules.md](references/rules.md#missing-rule-section)",
        ),
        "references/rules.md#missing-rule-section",
    ),
    (
        "fragment-only link with no heading in the same file",
        lambda dest: _append(dest / "references" / "catalog.md", "\nSee [below](#no-such-heading).\n"),
        "'#no-such-heading' names no heading or anchor in catalog.md",
    ),
    (
        "a misspelled checker name in a Check column (a substring of a real one is not enough)",
        lambda dest: _replace_first(dest / "references" / "rules.md", "script: scan_web,", "script: scan_web_typo,"),
        "names unknown checker 'scan_web_typo'",
    ),
    (
        "a scanner's rule whose Check column only names a longer checker",
        lambda dest: _replace_first(dest / "references" / "rules.md", "script: scan_web,", "script: scan_web_typo,"),
        "is implemented by scan_web but its Check column does not mention it",
    ),
    (
        "a source register row deleted while S1 still heads a row of another table",
        lambda dest: _delete_row(dest / "references" / "sources.md", "| S1 | gkurt, [How to unslop"),
        "missing source register entry S1",
    ),
    (
        "a linked resource row deleted",
        lambda dest: _delete_row(dest / "references" / "sources.md", "| R1 | [impeccable.style]"),
        "missing linked resource entry R1",
    ),
    (
        "a rule cites a source whose map row names another rule",
        lambda dest: _replace_once(dest / "references" / "rules.md", "| GW-04 | agent |", "| GW-03, GW-04 | agent |"),
        "copy-02 cites GW-03, but sources.md maps GW-03 only to copy-06",
    ),
]


def test_validate_kb_rejects_filtered_defects() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        dest = _kb_copy(tmp)
        # Fragments that do resolve pass: a heading slug, a fragment-only link and an explicit anchor.
        _append(
            dest / "references" / "catalog.md",
            "\n[rules](rules.md#copy-and-content) [top](#source-snapshot-checked-2026-12-29)"
            ' <a id="pinned"></a>[pinned](#pinned)\n',
        )
        ok = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
        assert ok.returncode == 0, f"resolvable fragments were rejected: {ok.stderr}"
    for name, mutate, expected in KB_NEGATIVE_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            dest = _kb_copy(tmp)
            mutate(dest)
            bad = run_cmd([sys.executable, str(dest / "scripts" / "validate_kb.py")])
            assert bad.returncode == 1, f"{name}: expected exit 1, got {bad.returncode}\n{bad.stdout}"
            assert expected in bad.stderr, f"{name}: {expected!r} not in {bad.stderr}"


class SkipTest(Exception):
    pass


def test_skill_structure() -> None:
    required = [
        SKILL_ROOT / "SKILL.md",
        SKILL_ROOT / "references" / "catalog.md",
        SKILL_ROOT / "references" / "rules.md",
        SKILL_ROOT / "references" / "sources.md",
        SKILL_ROOT / "references" / "profile-tips.md",
        SKILL_ROOT / "references" / "web.md",
        SKILL_ROOT / "references" / "android.md",
        SKILL_ROOT / "references" / "ios.md",
        SCRIPTS / "scan_web.py",
        SCRIPTS / "scan_compose_ui.py",
        SCRIPTS / "scan_swiftui.py",
        SCRIPTS / "audit_browser.js",
        SCRIPTS / "validate_kb.py",
    ]
    for path in required:
        assert path.exists(), f"missing {path}"
        assert path.stat().st_size > 100, f"suspiciously empty {path}"
    skill = (SKILL_ROOT / "SKILL.md").read_text(encoding="utf-8")
    for flag in ("--report-only", "--platform", "--scope", "--deep"):
        assert flag in skill, f"SKILL.md missing {flag}"
    for unsafe in ("--scope-placeholder", "2>/dev/null || true"):
        assert unsafe not in skill, f"SKILL.md contains broken example {unsafe}"
    # A copied ui-design folder has no README: the companion must be reachable by its own path.
    assert "(see the README)" not in skill and "see the README" not in skill, "SKILL.md points at a README"
    assert "<skill-dir>/../a11y-audit/scripts/scan_compose.py" in skill, "SKILL.md lacks the companion script path"


TESTS = [
    ("skill structure", test_skill_structure),
    ("web scanner fixtures/flags", test_web_scanner),
    ("compose scanner fixtures/flags", test_compose_scanner),
    ("swift scanner fixtures/flags", test_swift_scanner),
    ("browser audit (headless Chrome)", test_browser_audit),
    ("browser summary check catches relabelled findings", test_browser_summary_check_catches_relabelled_findings),
    ("KB validator positive/negative", test_validate_kb),
    ("scanner edge cases", test_scanner_edge_cases),
    ("findings match summary", test_findings_match_summary),
    ("explicit file path is scanned", test_explicit_file_ignores_parent_directory_names),
    ("directory walk prunes excluded dirs before entering them", test_directory_walk_prunes_excluded_dirs),
    ("web button labels (tags, arrows, aria-label)", test_web_button_labels),
    ("web multi-line button tags", test_web_multiline_button_tags),
    ("web button tag pattern is linear", test_button_tag_pattern_is_linear),
    ("compose named text argument", test_compose_named_text_argument),
    ("swift button label across lines", test_swift_button_label_across_lines),
    ("web commented-out buttons are not candidates", test_web_commented_out_buttons),
    ("web button text pattern is linear on whitespace", test_button_text_pattern_is_linear_on_whitespace),
    ("browser scrollbar zero dimension (0, 0px, 0.0 vs 0.5em)", test_browser_scrollbar_zero_dimension),
    ("browser selector keeps SVG case; CSS-sized media reserve space", test_browser_svg_selector_and_sized_media),
    ("web comment dialect table (script, markup, style bodies, stylesheets)", test_web_dialect_table),
    ("layout shift reports the largest session window, not the sum", test_layout_shift_reports_the_largest_session_window),
    ("layout shift reads late records before disconnecting", test_layout_shift_drains_late_records),
    ("browser selector reads the id attribute, not a form's named control", test_browser_selector_reads_the_id_attribute),
    ("browser aspect-ratio and RTL alignment", test_browser_aspect_ratio_and_rtl_alignment),
    ("swift named label closures in the argument list", test_swift_named_label_closures_in_argument_list),
    ("web comment markers in attribute values stay intact", test_web_comment_markers_in_attribute_values),
    ("web JSX comment stops at its first block close", test_web_jsx_comment_stops_at_first_block_close),
    ("web comment masking is linear on blank lines", test_web_blank_line_masking_is_linear),
    ("web comment masking is linear on openers", test_web_comment_masking_is_linear_on_openers),
    ("web comment masking table (masked copy and findings)", test_web_comment_masking_table),
    ("swift argument braces are linear", test_swift_argument_braces_are_linear),
    ("CSS comments are masked in both CSS passes", test_css_comments_are_masked_in_both_passes),
    ("web submit input across lines", test_web_submit_input_across_lines),
    ("literal labels across lines (Compose Text/contentDescription, Swift Button/Text)", test_literal_labels_across_lines),
    ("quote extraction is one pass (oracle and 16-64 KB ceiling)", test_quote_extraction_is_one_pass),
    ("swift comments and strings do not move label braces", test_swift_comments_do_not_move_label_braces),
    ("swift label depth is taken at the Button token", test_swift_label_depth_is_taken_at_the_button_token),
    ("swift Label(...) call does not leak into siblings", test_swift_label_call_does_not_leak_into_siblings),
    ("compose commented-out labels are not candidates", test_compose_commented_out_labels_are_not_candidates),
    ("KB validator checks SKILL.md links", test_validate_kb_checks_skill_links),
    ("code masking table (Kotlin and Swift: nesting, interpolation)", test_code_masking_table),
    ("native comments and interpolation end to end", test_native_comments_and_interpolation_end_to_end),
    ("swift label closures table (action vs label, next-line braces)", test_swift_label_closures_table),
    ("scanners have a runtime bound on adversarial inputs", test_scanners_have_a_runtime_bound),
    ("bounded patterns still match what they should", test_bounded_patterns_still_match),
    ("browser copy patterns match the scanners (and are linear in JS)", test_browser_copy_patterns_match_the_scanners),
    ("KB validator rejects defects a filter used to hide", test_validate_kb_rejects_filtered_defects),
]


def main() -> int:
    failures = 0
    skipped = 0
    for name, fn in TESTS:
        try:
            fn()
        except SkipTest as exc:
            skipped += 1
            print(f"SKIP {name}: {exc}")
        except Exception as exc:  # noqa: BLE001 - test runner reports all failures
            failures += 1
            print(f"FAIL {name}: {exc}")
        else:
            print(f"PASS {name}")
    passed = len(TESTS) - failures - skipped
    print(f"\n{passed} passed, {failures} failed, {skipped} skipped")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
