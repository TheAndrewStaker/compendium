#!/usr/bin/env python3
"""lint-fix.py: the fix tier of the lint, for findings with one obviously right repair.

`wiki lint --fix` runs this first, then the lint. Each fixer prints one FIXED line per change
and touches nothing else; nothing is staged or committed (review with `git diff`).

  unindexed  UNINDEXED page -> append `- [Title](page.md) — description` to the index.md that
             should list it (the page's own folder's, else the content dir's). Title falls back
             to the file name, the hook to nothing.
  stamp      a page changed since HEAD whose body really changed (whitespace and frontmatter
             ignored) -> timestamp: today, through `wiki-fm stamp`. An unchanged body is never
             stamped: that would be the rubber stamp the lint warns about.

Usage: lint-fix.py [--dry-run] [WIKI_ROOT]       Exit 0 (fixing is best-effort; lint judges).
"""
import os
import posixpath
import re
import subprocess
import sys

H = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, H)
import wikilib  # noqa: E402


def unindexed(kb, dry):
    out = subprocess.run([sys.executable, os.path.join(H, "lint-core.py"), kb],
                         capture_output=True, text=True, encoding="utf-8").stdout
    n = 0
    for m in re.finditer(r"^  UNINDEXED (.+?) \(not linked from an index\.md under (.+?)\)$",
                         out, re.M):
        page, cd = m.group(1), m.group(2).rstrip("/")
        own = posixpath.join(posixpath.dirname(page), "index.md")
        idx = own if os.path.isfile(os.path.join(kb, own)) else posixpath.join(cd, "index.md")
        if not os.path.isfile(os.path.join(kb, idx)):
            continue
        fm = wikilib.fm_block(wikilib.read(kb, page))
        title = wikilib.frontmatter_value(fm, "title") or \
            posixpath.splitext(posixpath.basename(page))[0].replace("-", " ")
        desc = (wikilib.frontmatter_value(fm, "description") or "").strip()
        desc = re.split(r"(?<=[.!?])\s", desc, 1)[0][:140]
        link = posixpath.relpath(page, posixpath.dirname(idx))
        row = f"- [{title}]({link})" + (f" — {desc}" if desc else "")
        if not dry:
            path = os.path.join(kb, idx)
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(text.rstrip("\n") + "\n" + row + "\n")
        print(f"FIXED unindexed {page} -> {idx}" + (" (dry run)" if dry else ""))
        n += 1
    return n


def stamp(kb, dry):
    # -z: no quoting of spaces or non-ASCII; --relative: paths from the wiki root even when the
    # wiki is a subfolder of its repository.
    changed = subprocess.run(["git", "diff", "--name-only", "-z", "--relative", "HEAD", "--",
                              "*.md"], cwd=kb, capture_output=True, text=True,
                             encoding="utf-8").stdout.split("\0")
    cfg = wikilib.load_config(kb)
    dirs = tuple(cfg.get("content_dirs") or ())
    pages = [p for p in changed if p.startswith(dirs) and posixpath.basename(p) != "index.md"
             and os.path.isfile(os.path.join(kb, p))]
    if not pages:
        return 0
    r = subprocess.run([sys.executable, os.path.join(H, "..", "bin", "wiki-fm"), "--root", kb,
                        "stamp", *pages] + (["--dry-run"] if dry else []),
                       capture_output=True, text=True, encoding="utf-8")
    n = 0
    for line in r.stdout.splitlines():
        m = re.match(r"^stamp (.+): timestamp (\S+)", line)
        if m:
            print(f"FIXED stamp {m.group(1)} -> {m.group(2)}" + (" (dry run)" if dry else ""))
            n += 1
    return n


def main(argv):
    dry = "--dry-run" in argv
    rest = [a for a in argv[1:] if a != "--dry-run"]
    kb = wikilib.resolve_root(rest[0] if rest else None)
    n = unindexed(kb, dry) + stamp(kb, dry)
    print(f"FIXES={n}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
