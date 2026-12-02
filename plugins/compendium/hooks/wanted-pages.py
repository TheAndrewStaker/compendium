#!/usr/bin/env python3
"""Wanted-pages report (the red-link ranking every big wiki grows): unresolved
[[name]] wikilinks are the deliberate marker for "a page worth writing"; this ranks
them by how often they are mentioned, so the most-wanted pages get written first
(MediaWiki's Special:WantedPages, Wikipedia's Most-wanted articles). Directories listed in
`wanted_exempt_dirs` are skipped.

A [[name]] is RESOLVED (not wanted) when a tracked page answers to it: its basename
(without .md), its title:, or one of its aliases: matches case-insensitively (spaces
and hyphens are interchangeable). [[target|display]] reads the target part; anchors
are ignored. Advisory report, never a gate; exits 0. Standalone:
    python3 hooks/wanted-pages.py [WIKI_ROOT]
Ends with: WANTED=<distinct names> MENTIONS=<total> WIKILINKS=<resolved [[...]] links>

A RESOLVED [[name]] is also reported, as WIKILINK: the wiki links existing pages with relative
markdown links, which GitHub renders, the link checks and orphan accounting follow, and
merge/split repoints. A [[name]] to an existing page gets none of that (Obsidian's own agent
skill recommends wikilinks, and editors type them by habit). lint's `wikilinks` budget can gate it.
"""
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wikilib

KB = wikilib.resolve_root(sys.argv[1] if len(sys.argv) > 1 else None)
os.chdir(KB)
# A dated log entry records what happened; it is not where the wiki declares a page
# worth writing, so [[...]] there is prose syntax rather than a marker.
exempt = tuple(wikilib.load_config(KB)["wanted_exempt_dirs"])
files = [f for f in wikilib.git_files(KB) if not exempt or not f.startswith(exempt)]


def norm(s):
    return re.sub(r"[\s_-]+", " ", s).strip().lower()


# every name an existing page answers to: basename, title, aliases (inline OR block
# style, via the shared wikilib.fm_aliases so this never disagrees with lint-core)
known = {}                     # name -> the page(s) answering to it
for f in files:
    known.setdefault(norm(os.path.splitext(os.path.basename(f))[0]), set()).add(f)
    fmblock = re.match(r"^---\n(.*?)\n---", wikilib.read(KB, f), re.S)
    if not fmblock:
        continue
    m = re.search(r"^title:\s*(.+)$", fmblock.group(1), re.M)
    if m:
        known.setdefault(norm(m.group(1).strip().strip("'\"")), set()).add(f)
    for a in wikilib.fm_aliases(fmblock.group(1)):
        known.setdefault(norm(a), set()).add(f)

wikilink = re.compile(r"\[\[([^\]\[]+)\]\]")
fence = re.compile(r"^\s*(```|~~~)")
mentions = collections.Counter()
pages = collections.defaultdict(set)
resolved = []                  # (page, the [[...]] as written, the page(s) it names)
for f in files:
    in_fence = False
    for line in wikilib.read(KB, f).split("\n"):
        if fence.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for m in wikilink.finditer(re.sub(r"`[^`]*`", "", line)):
            target = m.group(1).split("|")[0].split("#")[0].strip()
            if not target:
                continue
            if norm(target) in known:
                resolved.append((f, target, sorted(known[norm(target)])))
                continue
            mentions[norm(target)] += 1
            pages[norm(target)].add(f)

shown = mentions.most_common(20)
for name, n in shown:
    where = ", ".join(sorted(pages[name])[:4])
    print(f"  WANTED [[{name}]] ({n} mention{'s' if n > 1 else ''}: {where})")
if len(mentions) > len(shown):
    print(f"  ... {len(mentions) - len(shown)} more (top 20 shown)")
for f, target, where in resolved:
    rel = [os.path.relpath(p, os.path.dirname(f) or ".").replace(os.sep, "/") for p in where]
    hint = (f"write it as a relative link: ({rel[0]})" if len(rel) == 1
            else f"ambiguous ({', '.join(where)}); link the one meant with a relative link")
    print(f"  WIKILINK {f} [[{target}]] names an existing page; {hint}")
print(f"WANTED={len(mentions)} MENTIONS={sum(mentions.values())} WIKILINKS={len(resolved)}")
