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
import importlib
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

    # A saturated oklch() glow is a coloured shadow like an rgb() one. The browser hands the
    # value back in oklch syntax, so only a colour conversion can see its chroma.
    oklch_glow = [
        f for f in positive["findings"] if f["rule"] == "visual-02" and "glow-oklch" in f["selector"]
    ]
    assert oklch_glow, [f["selector"] for f in positive["findings"] if f["rule"] == "visual-02"]

    # Every candidate is counted, past the 30-per-rule display cap and past 10 (the old stop).
    with tempfile.TemporaryDirectory() as tmp:
        claims_html = Path(tmp) / "claims.html"
        claims = "".join(f"<p>Trusted by {n} teams</p>" for n in range(1, 36))
        claims_html.write_text(f"<!doctype html><html><body>{claims}</body></html>", encoding="utf-8")
        claims = run_browser_audit(chrome, str(claims_html))["summary"]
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
        pairs = run_browser_audit(chrome, str(pairs_html))["summary"]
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
    wrapped = [f["evidence"] for f in rows["findings"] if f["rule"] == "layout-09"]
    assert not any('"Ready"' in text or '"Short"' in text for text in wrapped), wrapped
    assert any('"Wraps across lines"' in text for text in wrapped), wrapped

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


def test_web_button_labels() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "buttons.jsx"
        page.write_text(
            '<button aria-label="Confirm"><svg /></button>\n'
            '<button onClick={() => save()}>Submit</button>\n',
            encoding="utf-8",
        )
        _, payload = scan_target("scan_web.py", page)
    hits = {(f["line"], f["evidence"]) for f in payload["findings"] if f["rule"] == "copy-05"}
    assert (1, 'aria-label "Confirm"') in hits, hits
    assert (2, 'button label "Submit"') in hits, hits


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
    started = time.monotonic()
    assert scan_web.BUTTON_TEXT_RE.search("<button " + "{" * 10000) is None
    assert scan_web.BUTTON_TEXT_RE.search("<button x=\"" + "a" * 10000) is None
    assert time.monotonic() - started < 1.0, "button tag pattern backtracks"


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
    assert scan_web.BUTTON_TEXT_RE.search(worst) is None
    elapsed = time.monotonic() - started
    assert elapsed < 1.0, f"button text pattern backtracks: {elapsed:.2f}s on 800 blank lines"
    # The capture still holds the label without its surrounding whitespace.
    match = scan_web.BUTTON_TEXT_RE.search("<button>\n   Submit  \n</button>")
    assert match and match.group(1) == "Submit", match and match.group(1)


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
        [],  # the line loop skips a line that opens with a comment, so only the masked copy is pinned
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
        "<button onClick={() => log(\"/* no */\", '// no', `<!-- no --> // no`)}>Submit</button>\n",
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
        "a comparison is not a tag, so its string is read as text",
        'if (a <b) s = "<!-- <button>Submit</button> -->";\n',
        'if (a <b) s = "' + B("<!-- <button>Submit</button> -->") + '";\n',
        [],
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
    }
    for name, source in cases.items():
        started = time.monotonic()
        masked = scan_web.mask_markup_comments(source)
        list(scan_web.BUTTON_TEXT_RE.finditer(masked))
        elapsed = time.monotonic() - started
        assert elapsed < 1.0, f"{name}: comment masking backtracks ({elapsed:.2f}s)"
        assert len(masked) == len(source), name
        assert masked.count("\n") == source.count("\n"), name
    # The results, not only the timings.
    assert scan_web.mask_markup_comments(cases["unterminated block comments"]).strip() == ""
    assert scan_web.mask_markup_comments(cases["long unterminated comment"]).strip() == ""
    assert scan_web.mask_markup_comments(cases["many blank lines"]).strip() == ""
    assert scan_web.mask_markup_comments(cases["long tag name"]) == cases["long tag name"]


def test_swift_argument_braces_are_linear() -> None:
    # Braces inside the action closure are not argument boundaries, so no prefix is searched for them.
    source = 'Button(action: { ' + "if true {}; " * 10000 + '}, label: { Text("Submit") })\n'
    started = time.monotonic()
    hits = swift_copy05_hits(source)
    elapsed = time.monotonic() - started
    assert elapsed < 1.0, f"swift label tracking is quadratic ({elapsed:.2f}s)"
    assert hits == [(1, 'Text("Submit")')], hits


def test_browser_scrollbar_zero_dimension() -> None:
    chrome = find_chrome()
    if not chrome:
        raise SkipTest("headless Chrome not found; set CHROME_BIN to run browser tests")
    report = run_browser_audit(chrome, "browser-scrollbar.html")
    hidden = sorted(f["selector"] for f in report["findings"] if f["rule"] == "behavior-09")
    # 0.5em, 0.75rem and max-width: 0 leave the bar visible; 0px, 0, 0.0 and display:none hide it.
    assert hidden == [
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
        # The Android reference links to the companion skill, so the copy needs it to validate.
        shutil.copytree(SKILL_ROOT.parent / "a11y-audit", skills / "a11y-audit")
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
    ("KB validator positive/negative", test_validate_kb),
    ("scanner edge cases", test_scanner_edge_cases),
    ("findings match summary", test_findings_match_summary),
    ("explicit file path is scanned", test_explicit_file_ignores_parent_directory_names),
    ("web button labels (tags, arrows, aria-label)", test_web_button_labels),
    ("web multi-line button tags", test_web_multiline_button_tags),
    ("web button tag pattern is linear", test_button_tag_pattern_is_linear),
    ("compose named text argument", test_compose_named_text_argument),
    ("swift button label across lines", test_swift_button_label_across_lines),
    ("web commented-out buttons are not candidates", test_web_commented_out_buttons),
    ("web button text pattern is linear on whitespace", test_button_text_pattern_is_linear_on_whitespace),
    ("browser scrollbar zero dimension (0, 0px, 0.0 vs 0.5em)", test_browser_scrollbar_zero_dimension),
    ("swift named label closures in the argument list", test_swift_named_label_closures_in_argument_list),
    ("web comment markers in attribute values stay intact", test_web_comment_markers_in_attribute_values),
    ("web JSX comment stops at its first block close", test_web_jsx_comment_stops_at_first_block_close),
    ("web comment masking is linear on blank lines", test_web_blank_line_masking_is_linear),
    ("web comment masking is linear on openers", test_web_comment_masking_is_linear_on_openers),
    ("web comment masking table (masked copy and findings)", test_web_comment_masking_table),
    ("swift argument braces are linear", test_swift_argument_braces_are_linear),
    ("swift comments and strings do not move label braces", test_swift_comments_do_not_move_label_braces),
    ("swift label depth is taken at the Button token", test_swift_label_depth_is_taken_at_the_button_token),
    ("swift Label(...) call does not leak into siblings", test_swift_label_call_does_not_leak_into_siblings),
    ("compose commented-out labels are not candidates", test_compose_commented_out_labels_are_not_candidates),
    ("KB validator checks SKILL.md links", test_validate_kb_checks_skill_links),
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
