#!/usr/bin/env python3
"""Compute a BOUNDED candidate scope for a reflection pass, so the LLM judgment pass stays
scoped and never runs over the whole wiki.

Scope = union of, in priority order:
  (a) source-freshness RE-CHECK / ORPHANED-SOURCE pages (hooks/stale-source.py): the
      range's changes, then every page still due (--due), so a page left out of one
      pass stays a candidate until its re-verification is recorded,
  (b) the top missed-link pages (hooks/missed-links.py),
  (b2) up to --nav (default 3, at most a fifth of --cap) NAV-ONLY pages (lint-core: linked
      only from indexes and landmarks), skipping a page with a current verification younger
      than stale_days, so a page judged standalone leaves the queue for a while, not for good
      ("standalone" goes out of date when other pages are written, not when this one changes).
      Every NAV-ONLY page in the printed scope is marked "(nav-only)", whichever rule brought
      it in, so reflect asks the link question before recording it as holding,
  (c) pages due a re-check (lint's STALE rule, wikilib.stale_reason), longest-unchecked first
      (the later of generated and verified), so a pass that records "still holds" moves on to
      new pages next time; when none is due, the longest-unchecked evergreen pages instead.
Capped (default 15); the cap drops from the end of that order. --type keeps only pages of
those types (comma-separated), e.g. a pass over concepts alone. Usage:
    python3 hooks/reflect-scope.py [--range A..B] [--oldest N] [--cap N] [--nav N] [--type T[,T]] [WIKI_ROOT]
"""
import datetime
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wikilib


def opt(args, name, default):
    if name in args:
        i = args.index(name)
        val = args[i + 1]
        del args[i:i + 2]
        return val
    return default


a = sys.argv[1:]
rng = opt(a, "--range", None)
oldest = int(opt(a, "--oldest", 8))
CAP = int(opt(a, "--cap", 15))
# The nav quota is a share of the cap, never all of it: --cap 15 -> 3, 6 -> 1, 3 -> 0.
NAV = min(int(opt(a, "--nav", 3)), CAP // 5)
types = {t.strip() for t in (opt(a, "--type", "") or "").split(",") if t.strip()}
KB = wikilib.resolve_root(a[0] if a else None)
cfg = wikilib.load_config(KB)
H = os.path.dirname(os.path.abspath(__file__))
os.chdir(KB)


def run(script, *extra):
    return subprocess.run(
        [sys.executable, os.path.join(H, script), *extra, KB],
        capture_output=True, text=True, encoding="utf-8", errors="replace",
    ).stdout


texts = {}


def text_of(f):
    if f not in texts:
        try:
            texts[f] = open(f, encoding="utf-8", errors="replace").read()
        except OSError:
            texts[f] = ""
    return texts[f]


def type_of(f):
    return (wikilib.frontmatter_value(wikilib.fm_block(text_of(f)) or "", "type") or "").strip().strip("'\"")


scope = {}  # insertion-ordered: the cap keeps the highest-priority candidates


def add(f):
    if not types or type_of(f) in types:
        scope.setdefault(f)


for extra in (["--range", rng] if rng else [], ["--due"]):
    for ln in run("stale-source.py", *extra).splitlines():
        m = re.search(r"(?:RE-CHECK|ORPHANED-SOURCE) (\S+)", ln)
        if m:
            add(m.group(1))
for ln in run("missed-links.py").splitlines():
    m = re.search(r"MISSED-LINK (\S+)", ln)
    if m:
        add(m.group(1))
# Every NAV-ONLY page, also to mark one that enters the scope by another rule (always run: the
# mark is what makes reflect ask the link question; ~1 s on 300 pages).
nav = subprocess.run([sys.executable, os.path.join(H, "lint-core.py"), KB], capture_output=True,
                     text=True, encoding="utf-8", errors="replace",
                     env=dict(os.environ, WIKI_LINT_LIST_NAV="1")).stdout
nav_only = [m.group(1) for m in (re.match(r"\s*NAV-ONLY (\S+)", ln) for ln in nav.splitlines()) if m]
recent = datetime.date.today() - datetime.timedelta(days=int(cfg.get("stale_days") or 120))
added = 0   # counts only pages this rule adds, not ones already in scope
for f in nav_only:
    if added >= NAV:
        break
    v = wikilib.trust_of(text_of(f))
    # A current verification younger than stale_days means it was judged (e.g. standalone). It
    # expires: "standalone" is a claim about the rest of the wiki, which changes without this page.
    if v["tier"] != "unverified" and v["verified"] and v["verified"] >= recent.isoformat():
        continue
    if (not types or type_of(f) in types) and f not in scope:
        add(f)
        added += 1

content_dirs = tuple(cfg["content_dirs"])
exempt = set(cfg.get("stale_exempt_types") or [])
due, evergreen = [], []
for f in wikilib.git_files(KB):
    if not f.startswith(content_dirs) or os.path.basename(f) == "index.md" or not f.endswith(".md"):
        continue
    t = text_of(f)
    seen = wikilib.checked_on(wikilib.fm_block(t) or "")
    if not seen:
        continue
    if types and type_of(f) not in types:
        continue
    if wikilib.stale_reason(t, f, cfg):
        due.append((seen, f))
    elif type_of(f) not in exempt and not wikilib.supersede_marker(t):
        evergreen.append((seen, f))
for _, f in sorted(due)[:max(oldest, CAP)] or sorted(evergreen)[:oldest]:
    add(f)

out = list(scope)[:CAP]
nav_set = set(nav_only)
for f in out:
    print(f"  {f}  (nav-only)" if f in nav_set else f"  {f}")
print(f"SCOPE_COUNT={len(out)} (of {len(scope)} candidates; capped at {CAP}; "
      f"{len(due)} due a re-check{'; types ' + ','.join(sorted(types)) if types else ''})")
