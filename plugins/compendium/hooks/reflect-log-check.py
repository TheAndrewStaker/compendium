#!/usr/bin/env python3
"""Check a reflection log's source-settled lane before reflect writes or applies it.

    python3 hooks/reflect-log-check.py <reflection-log.md> [WIKI_ROOT]

Reflect sorts findings into three lanes (skills/reflect/SKILL.md): "Applied from sources" (settled
by a primary artifact, applied after one "go"), "Questions for the owner" (current state only the
owner knows) and "Proposals" (checkboxes, as before). The first lane is the only one written
without a per-item tick, so its evidence is checked here, deterministically:

  - every item under "## Applied from sources" or "## Checked, still holds" names its evidence
    as `evidence: <token>`;
  - the token is a primary artifact: a URL, a commit id, or a path outside the wiki's content
    directories (a repo file, a staged source under sources/);
  - a wiki content page is never evidence. The first applied pass on the home wiki (2026-12-04)
    auto-confirmed two clock claims from another wiki page, a snapshot that was already stale.

Prints one REFLECT-EVIDENCE line per bad item and REFLECT_EVIDENCE=<bad>/<items>.
Exits 1 when any item fails, else 0. Proposals and questions are not checked: a person decides them.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wikilib

CHECKED = ("applied from sources", "checked, still holds")
URL = re.compile(r"^https?://\S+$")
COMMIT = re.compile(r"^(?:commit:?)?[0-9a-f]{7,40}$")


def token(item):
    m = re.search(r"evidence:\s*`?([^`\s]+)`?", item, re.I)
    return m.group(1).rstrip(".,;)") if m else ""


def is_wiki_page(tok, kb, content_dirs):
    path = tok.split("#", 1)[0]
    path = re.sub(r":\d+(?:-\d+)?$", "", path)          # path:line or path:line-line
    if os.path.isabs(path) or re.match(r"^[A-Za-z]:[\\/]", path):
        try:
            rel = os.path.relpath(os.path.abspath(path), kb)
        except ValueError:                               # another drive: outside the wiki
            return False
        if rel.startswith(".."):
            return False
        path = rel
    path = path.replace("\\", "/").lstrip("./")
    return path.startswith(content_dirs) or (path.endswith(".md") and "/" not in path)


def main():
    if len(sys.argv) < 2:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    log = sys.argv[1]
    kb = str(wikilib.resolve_root(sys.argv[2] if len(sys.argv) > 2 else None))
    cfg = wikilib.load_config(kb)
    content_dirs = tuple(d.rstrip("/") + "/" for d in cfg.get("content_dirs") or [])
    with open(log, encoding="utf-8") as fh:
        text = fh.read()
    section, items, bad = "", 0, 0
    for n, ln in enumerate(text.splitlines(), 1):
        h = re.match(r"^#{2,3}\s+(.*?)\s*$", ln)
        if h:
            section = h.group(1).lower()
            continue
        # every list item in a checked section: applied edits are checkboxes, holds are plain lines
        if not section.startswith(CHECKED) or not re.match(r"^\s*- ", ln):
            continue
        if re.search(r"record all of these", ln, re.I):    # the batch box carries no claim
            continue
        items += 1
        tok = token(ln)
        why = ("no `evidence:`" if not tok
               else "" if URL.match(tok) or COMMIT.match(tok)
               else "a wiki page is not evidence; ask the owner or propose it instead"
               if is_wiki_page(tok, kb, content_dirs) else "")
        if why:
            bad += 1
            print(f"  REFLECT-EVIDENCE {os.path.basename(log)}:{n} ({why})")
    print(f"REFLECT_EVIDENCE={bad}/{items}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
