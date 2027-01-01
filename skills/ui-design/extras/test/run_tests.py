#!/usr/bin/env python3
"""Run ui-design deterministic tests (stdlib + local headless Chrome if present).

Usage:
  python3 skills/ui-design/extras/test/run_tests.py

Covers:
- static scanner positive/negative fixtures for web, Compose, SwiftUI;
- JSON output, --only filtering, --strict exit codes, invalid flags/paths;
- audit_browser.js in headless Chrome on positive/negative fixtures;
- validate_kb.py, including a broken-source-map negative test.
"""

from __future__ import annotations

import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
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


def assert_static_scanner(scanner: str, positive: str, negative: str, expected_rules: set[str]) -> None:
    code, payload = json_scan(scanner, positive)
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

    proc = run_scanner(scanner, positive, ["--strict", "--only", "copy-05"])
    assert proc.returncode == 1, f"{scanner} strict --only should exit 1"
    assert "[copy-05]" in proc.stdout
    assert "[visual-02]" not in proc.stdout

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
    summary = positive["summary"]
    assert summary["total"] == sum(summary["byRule"].values()), "total must count every candidate, capped or not"
    assert summary["displayed"] == len(positive["findings"])
    if summary["rulesWithMoreCandidates"]:
        assert summary["total"] > summary["displayed"]
    else:
        assert summary["total"] == summary["displayed"]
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
    assert table["summary"]["byRule"].get("layout-12", 0) >= 1, table["summary"]

    negative = run_browser_audit(chrome, "browser-negative.html")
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
            "::-webkit-scrollbar { height: 0; }\n",
            encoding="utf-8",
        )
        payload = json_scan("scan_web.py", str(scrollbar))[1]
        hidden = sorted(f["line"] for f in payload["findings"] if f["rule"] == "behavior-09")
        assert hidden == [3, 4], hidden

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


TESTS = [
    ("skill structure", test_skill_structure),
    ("web scanner fixtures/flags", test_web_scanner),
    ("compose scanner fixtures/flags", test_compose_scanner),
    ("swift scanner fixtures/flags", test_swift_scanner),
    ("browser audit (headless Chrome)", test_browser_audit),
    ("KB validator positive/negative", test_validate_kb),
    ("scanner edge cases", test_scanner_edge_cases),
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
