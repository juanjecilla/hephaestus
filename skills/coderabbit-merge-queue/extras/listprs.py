#!/usr/bin/env python3
"""Print the queue steps for every open PR, parents before stacked children.

  listprs.py [--skip N,N,...]      # steps on one line: `N`, and `base:N` before a stacked PR

Reads `gh pr list` for $REPO (BASE_BRANCH, default develop). Left out: bot-authored PRs
(CodeRabbit skips them; merge those by hand), PRs in $HOLDS (a file, one number per line, `#` comments)
or --skip, PRs already done (--skip), and anything stacked on a left-out PR.
PRIORITY (space-separated numbers) goes first, with the PRs they stack on pulled ahead of them;
everything else runs in number order. A stacked child follows its parent directly.
"""
import json, os, subprocess, sys

repo = os.environ.get("REPO") or subprocess.check_output(
    ["gh", "repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"], text=True).strip()
base = os.environ.get("BASE_BRANCH", "develop")
skip = set()
a = sys.argv[1:]
if a[:1] == ["--skip"] and len(a) > 1:
    skip |= {int(x) for x in a[1].split(",") if x}
holds = os.environ.get("HOLDS")
if holds and os.path.exists(holds):
    for line in open(holds):
        line = line.split("#")[0].strip()
        if line.isdigit():
            skip.add(int(line))
prs = json.loads(subprocess.check_output(
    ["gh", "pr", "list", "--repo", repo, "--state", "open", "--limit", "1000",
     "--json", "number,headRefName,baseRefName,author"], text=True))
by = {p["number"]: p for p in prs}
heads = {}
for p in prs:
    heads.setdefault(p["headRefName"], []).append(p["number"])

def bot(p):
    return p["author"].get("is_bot") or p["author"].get("login", "").startswith("app/") or "[bot]" in p["author"].get("login", "")

def parent(n):
    b = by[n]["baseRefName"]
    if b == base:
        return None
    c = [m for m in heads.get(b, []) if m != n]
    return c[0] if c else -1          # -1: base branch has no open PR

dead = {n for n, p in by.items() if bot(p) or n in skip}
changed = True
while changed:                         # a child of a left-out PR (or of an orphaned base) stays out
    changed = False
    for n in by:
        if n in dead:
            continue
        par = parent(n)
        if par == -1 or (par is not None and par in dead):
            dead.add(n); changed = True
live = sorted(n for n in by if n not in dead)
kids = {}
for n in live:
    par = parent(n)
    if par is not None:
        kids.setdefault(par, []).append(n)
out, seen = [], set()
def emit(n, subtree=True):
    if n in seen:
        return
    seen.add(n)
    par = parent(n)
    if par is not None:
        emit(par, False)               # a parent always runs (and merges) before its child
        out.append(f"base:{n}")
    out.append(str(n))
    if subtree:
        for k in kids.get(n, []):
            emit(k)
for n in [int(x) for x in os.environ.get("PRIORITY", "").split()]:
    if n in live:
        emit(n, False)                 # a priority PR alone: its other children wait their turn
for n in live:
    if parent(n) is None:
        emit(n)
print(" ".join(out))
