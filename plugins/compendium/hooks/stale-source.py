#!/usr/bin/env python3
"""Source-freshness triage (semantic-staleness signal). Triggered tool, NOT a commit gate.

A page declares the sources it was written from in OKF `sources:` (legacy: `synthesized_from:`; distinct from
OKF's `resource:`, which is the asset a concept *describes*). When that source changes
substantively after the page was last verified, the synthesis may be behind it -> RE-CHECK.

Modes:
  (default)  DIFF-TRIGGERED: flag pages whose synthesized_from appears in a commit range's
             diff (default HEAD~1..HEAD; override with --range A..B). Whitespace-only source
             changes are ignored (git diff -w).
  --standing BACKSTOP for sources OUTSIDE this repo (external abs paths): compare the
             source's commit time to the page's verification time when both record a time of
             day, else their dates.
  --due      every path source, inside the repo or out: a source whose last commit is
             newer than the page's verification date. No range or cursor, so a flag
             clears only when the page records a re-verification (OKF `verified`; legacy `reviewed:`). Pages under
             `stale_exempt_dirs` are skipped. Used at session start, by wrap and by reflect.

Always reported (both modes):
  ORPHANED-SOURCE  synthesized_from is a path that no longer exists.
  UNCHECKABLE      synthesized_from is a URL (no fetch configured) or free-text description.

Verification date = the newest `verified[].at`, else `generated.at` (legacy: reviewed, timestamp). We do NOT auto-expire by age
(staleness is a symptom, not a timer). Usage:
    python3 hooks/stale-source.py [--range A..B | --standing | --due] [WIKI_ROOT]
"""
import datetime
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wikilib

args = sys.argv[1:]
due = "--due" in args
standing = "--standing" in args or due
args = [a for a in args if a not in ("--standing", "--due")]
rng = "HEAD~1..HEAD"
if "--range" in args:
    i = args.index("--range")
    rng = args[i + 1]
    del args[i:i + 2]
KB = wikilib.resolve_root(args[0] if args else None)
os.chdir(KB)


def sh(*a):
    return subprocess.run(a, capture_output=True, text=True).stdout


files = wikilib.git_files(KB)
if due:
    exempt = tuple(wikilib.load_config(KB).get("stale_exempt_dirs") or ())
    files = [f for f in files if not (exempt and f.startswith(exempt))]


def verif_date(text):
    return wikilib.checked_on(wikilib.fm_block(text))


def verif_instant(text):
    return wikilib.checked_instant(wikilib.fm_block(text))


def resolve(page, sf):
    sf = re.sub(r'\s+"[^"]*"$', "", sf).strip()
    kind = wikilib.citation_kind(sf)
    if kind != "path":
        return (kind, sf)
    p = os.path.expanduser(sf)
    if not os.path.isabs(p):
        p = os.path.normpath(os.path.join(os.path.dirname(page), sf))
    return ("path", p)


def parse_instant(v):
    try:
        d = datetime.datetime.fromisoformat((v or "").strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    return d if d.tzinfo else None


def git_instant(path):
    """Commit time (aware) of a source outside this repo, or None."""
    d = path if os.path.isdir(path) else (os.path.dirname(path) or ".")
    root = sh("git", "-C", d, "rev-parse", "--show-toplevel").strip()
    if not root:
        return None
    follow = [] if os.path.isdir(path) else ["--follow"]
    out = sh("git", "-C", root, "log", "-1", *follow, "--format=%cI", "--",
             os.path.relpath(path, root)).strip()
    return parse_instant(out)


def git_date(path):
    d = path if os.path.isdir(path) else (os.path.dirname(path) or ".")
    root = sh("git", "-C", d, "rev-parse", "--show-toplevel").strip()
    if root:
        rel = os.path.relpath(path, root)
        follow = [] if os.path.isdir(path) else ["--follow"]
        out = sh("git", "-C", root, "log", "-1", *follow, "--format=%cs", "--", rel).strip()
        if out:
            return out
    try:
        return datetime.date.fromtimestamp(os.path.getmtime(path)).isoformat()
    except OSError:
        return None


def kb_dates():
    """{repo-relative path: (date, commit instant) of its last commit}, from one log pass."""
    out = subprocess.run(["git", "log", "--format=%x00%cs %cI", "--name-only"],
                         capture_output=True, text=True).stdout
    dates, cur = {}, None
    for line in out.splitlines():
        if line.startswith("\0"):
            d, _, i = line[1:].partition(" ")
            cur = (d, parse_instant(i))
        elif line and cur:
            dates.setdefault(os.path.normpath(line), cur)
    return dates


changed = set()
dates = kb_dates() if due else {}
if not standing:
    base = sh("git", "diff", "-w", "--name-only", rng).splitlines()
    changed = {os.path.normpath(p) for p in base if p}

recheck, orphaned, uncheckable = [], [], []
for f in files:
    text = open(f, encoding="utf-8", errors="replace").read()
    # every declared source, not just the first: a page listing five gets five checked
    for sf in wikilib.frontmatter_sources(text):
        kind, target = resolve(f, sf)
        if kind in ("url", "freetext"):
            uncheckable.append((f, target, "a URL" if kind == "url" else "free-text"))
            continue
        # realpath both sides so a symlinked root (e.g. macOS /var -> /private/var) doesn't
        # corrupt the relative path computation below.
        real_target = os.path.realpath(target)
        real_kb = os.path.realpath(KB)
        inside_kb = real_target.startswith(real_kb + os.sep)
        if not os.path.exists(target):
            orphaned.append((f, sf))
            continue
        if standing:
            if inside_kb and not due:
                continue
            if inside_kb:
                if not os.path.isfile(target):
                    continue
                sd, si = dates.get(os.path.normpath(os.path.relpath(real_target, real_kb)),
                                   (None, None))
            else:
                sd, si = git_date(target), git_instant(target)
            vd = verif_date(text)
            vi = verif_instant(text)
            if sd and vd:
                if vi and si:
                    # both sides carry a time of day: a source changed later the same day counts
                    if si > vi:
                        recheck.append((f, sf, f"source {si.isoformat()} > verified {vi.isoformat()}"))
                elif sd > vd:
                    recheck.append((f, sf, f"source {sd} > verified {vd}"))
        else:
            if inside_kb and os.path.isfile(target):
                rel = os.path.normpath(os.path.relpath(real_target, real_kb))
                if rel in changed:
                    recheck.append((f, sf, f"changed in {rng}"))

for f, sf, why in sorted(recheck):
    print(f"  RE-CHECK {f}  (source {sf}: {why})")
for f, sf in sorted(orphaned):
    print(f"  ORPHANED-SOURCE {f}  (source {sf} no longer exists)")
for f, sf, why in sorted(uncheckable):
    print(f"  UNCHECKABLE {f}  (source {sf} is {why})")
print(f"RECHECK={len(recheck)} ORPHANED={len(orphaned)} UNCHECKABLE={len(uncheckable)}")
