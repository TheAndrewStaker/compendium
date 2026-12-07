#!/usr/bin/env python3
"""lint-fix.py: the fix tier of the lint, for findings with one obviously right repair.

`wiki lint --fix` runs this first, then the lint. Each fixer prints one FIXED line per change
and touches nothing else; nothing is staged or committed (review with `git diff`).

  unindexed  UNINDEXED page -> append `- [Title](page.md) — description` to the index.md that
             should list it (the page's own folder's, else the content dir's). Title falls back
             to the file name, the hook to nothing.
  okf        a page still on old keys (OKF v0.1 timestamp; compendium's reviewed, synthesized_from, remote_url) -> OKF v0.3: timestamp -> generated {by, at},
             reviewed -> verified {by, at}, synthesized_from -> sources (`- resource:` each), remote_url -> resource.
             The actor is okf.actor (default process:compendium). Frontmatter only.
  stamp      a page changed since HEAD whose body really changed (whitespace and frontmatter
             ignored) -> generated.at: now, through `wiki-fm stamp`. An unchanged body is never
             stamped: that would be the rubber stamp the lint warns about.

  index-fm   a subdirectory index.md with frontmatter -> the block removed (OKF v0.3 §8: only
             the bundle-root index.md may carry frontmatter). The body is kept as it is.
  review-date an evergreen page with no stale_after -> stale_after: its last-checked day plus
             stale_days (OKF 5.5: the page states its own review deadline). A past deadline stays past.
  deprecate  a page with superseded_by: and no status: -> status: deprecated (OKF §5.4 gives
             superseded_by its meaning only beside status: deprecated). A status the page already
             has is left for a person (PORT-STATUS reports one outside the OKF values).

Usage: lint-fix.py [--dry-run] [--only=FIXER] [WIKI_ROOT]       Exit 0 (fixing is best-effort; lint judges).
"""
import json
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
        m = re.match(r"^stamp (.+): (?:generated|timestamp) (\S+)", line)
        if m:
            print(f"FIXED stamp {m.group(1)} -> {m.group(2)}" + (" (dry run)" if dry else ""))
            n += 1
    return n


def _key_span(lines, key):
    """(start, end) of a top-level key and its continuation lines (indented or `- ` items)."""
    start = next((i for i, l in enumerate(lines) if re.match(re.escape(key) + r":", l)), None)
    if start is None:
        return None
    end = start + 1
    while end < len(lines) and (lines[end].startswith((" ", "\t", "-")) or not lines[end].strip()):
        end += 1
    while end > start + 1 and not lines[end - 1].strip():
        end -= 1
    return start, end


def _plain_list(block):
    """True when a synthesized_from block holds only plain entries (an inline value, or one
    `- item` per line, none a mapping, or a folded block of comma-separated paths or URLs): the
    only shapes `- resource:` lines carry without loss.
    Anything richer (`- path: x` with a `note:` under it) is left for a person."""
    first = block[0].split(":", 1)[1].strip()
    if "{" in first:
        return False
    if first in (">", ">-", "|", "|-"):
        # locators separated by a comma and whitespace; an entry holding a space or a comma
        # is one the reader would split or merge, so it is left
        # a trailing comma may be part of the last locator; the reader must agree entry by entry
        text = " ".join(l.strip() for l in block[1:] if l.strip())
        if text.endswith(","):
            return False
        items = [i for i in re.split(r",\s+", text) if i]
        key = block[0].split(":", 1)[0]
        return bool(items) and not any(re.search(r"[\s,]", i) for i in items) \
            and items == wikilib.fm_sources("\n".join(block), key)
    for line in block[1:]:
        if not line.strip():
            continue
        m = re.match(r"^\s*-\s+(.*)$", line)
        if not m or re.match(r"^[\w-]+:(\s|$)", m.group(1)) or "{" in m.group(1):
            return False
    return True


def okf_migrate_text(text, actor):
    """A page with its old keys (OKF v0.1, compendium's own) rewritten to OKF v0.3 (or None when nothing changes):
    timestamp -> generated {by, at}, reviewed -> verified {by, at}, synthesized_from -> sources
    (one `- resource:` per entry; free text stays as a scope descriptor). A key whose OKF name is
    already present is left for a human to reconcile. A title or description strict YAML
    rejects (an unquoted ': ') is quoted."""
    m = re.match(r"^---\n(.*?)\n---", text, re.S)
    if not m:
        return None
    fm = m.group(1)
    lines = fm.split("\n")
    changed = False
    for legacy, new in (("timestamp", "generated"), ("reviewed", "verified")):
        span = _key_span(lines, legacy)
        if not span or _key_span(lines, new):
            continue
        val = wikilib.frontmatter_value(fm, legacy) or ""
        at = val.strip().strip("'\"")
        if not re.match(r"^\d{4}-\d{2}-\d{2}", at):
            continue
        lines[span[0]:span[1]] = [wikilib.event_line(new, actor, at)]
        changed = True
    span = _key_span(lines, "remote_url")
    if span and not _key_span(lines, "resource") and span[1] - span[0] == 1:
        lines[span[0]] = "resource:" + lines[span[0]][len("remote_url:"):]
        changed = True
    span = _key_span(lines, "synthesized_from")
    if span and not _key_span(lines, "sources") and _plain_list(lines[span[0]:span[1]]):
        entries = wikilib.fm_sources("\n".join(lines[span[0]:span[1]]), "synthesized_from")
        lines[span[0]:span[1]] = wikilib.source_lines(entries) if entries else ["sources: []"]
        changed = True
    if not changed:
        return None
    # A page this rewrites must pass the gate it is committed through: quote a title or
    # description that strict YAML reads as a nested mapping (same string, now parseable).
    for i, line in enumerate(lines):
        q = re.match(r"^(title|description): (.+)$", line)
        if q and ": " in q.group(2) and " #" not in q.group(2) and q.group(2)[0] not in "'\"[{|>":
            lines[i] = f"{q.group(1)}: {json.dumps(q.group(2).rstrip(), ensure_ascii=False)}"
    return "---\n" + "\n".join(lines) + "\n---" + text[m.end():]


def okf_migrate(kb, dry):
    actor = wikilib.okf_actor(kb)
    n = 0
    for page in wikilib.git_files(kb):
        path = os.path.join(kb, page)
        if not os.path.isfile(path):
            continue
        try:
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
        except UnicodeDecodeError:
            # Rewriting it would replace the bytes it cannot read; leave it for a person.
            print(f"SKIPPED okf {page} (not valid UTF-8; left unchanged)")
            continue
        new = okf_migrate_text(text.replace("\r\n", "\n"), actor)
        fm = re.match(r"^---\n(.*?)\n---", new or text.replace("\r\n", "\n"), re.S)
        left = [k for k in ("timestamp", "reviewed", "synthesized_from", "remote_url")
                if fm and re.search(rf"(?m)^{k}:", fm.group(1))]
        if left:
            print(f"LEFT okf {page} ({', '.join(left)}: a shape the converter cannot carry; convert by hand)")
        if new is None:
            continue
        if not dry:
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(new)
        print(f"FIXED okf {page} -> OKF v0.3 fields" + (" (dry run)" if dry else ""))
        n += 1
    return n


def _rewrite(kb, page, dry, fn, label):
    path = os.path.join(kb, page)
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read().replace("\r\n", "\n")
    except (OSError, UnicodeDecodeError):
        return 0
    new = fn(page, text)
    if new is None or new == text:
        return 0
    if not dry:
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(new)
    print(f"FIXED {label} {page}" + (" (dry run)" if dry else ""))
    return 1


def index_fm(kb, dry):
    def strip(page, text):
        if posixpath.basename(page) != "index.md" or "/" not in page:
            return None
        m = re.match(r"^---\n.*?\n---[ \t]*\n\n?", text, re.S)
        return text[m.end():] if m else None
    return sum(_rewrite(kb, p, dry, strip, "index-fm") for p in wikilib.git_files(kb))


def review_date(kb, dry):
    """An evergreen page with no stale_after gets one: the day it was last checked (the later
    of generated.at and the newest verified[].at) plus stale_days. A deadline already in the
    past stays in the past, so a page nobody re-read does not start to look checked. Nothing
    else in the header moves (a deadline is not a content change)."""
    cfg = wikilib.load_config(kb)

    def add(page, text):
        m = re.match(r"^---\n(.*?)\n---", text, re.S)
        if not m or not wikilib.owes_review_date(text, page, cfg) \
                or (wikilib.frontmatter_value(m.group(1), "stale_after") or "").strip():
            return None
        due = wikilib.review_deadline(wikilib.checked_on(m.group(1)), cfg)
        empty = re.search(r"^stale_after:[ \t]*$", m.group(1), re.M)
        if empty:                       # a bare key: fill it, a second one is a duplicate key
            at = m.start(1) + empty.start()
            return text[:at] + f'stale_after: "{due}"' + text[m.start(1) + empty.end():]
        return text[:m.end(1)] + f'\nstale_after: "{due}"' + text[m.end(1):]
    return sum(_rewrite(kb, p, dry, add, "review-date") for p in wikilib.git_files(kb))


def deprecate(kb, dry):
    def mark(page, text):
        m = re.match(r"^---\n(.*?)\n---", text, re.S)
        if not m or not re.search(r"^superseded_by:\s*\S", m.group(1), re.M) \
                or re.search(r"^status:", m.group(1), re.M):
            return None
        return "---\n" + m.group(1) + "\nstatus: deprecated\n---" + text[m.end():]
    return sum(_rewrite(kb, p, dry, mark, "deprecate") for p in wikilib.git_files(kb)
               if p.endswith(".md"))


def main(argv):
    dry = "--dry-run" in argv
    rest = [a for a in argv[1:] if a != "--dry-run"]
    only = next((a.split("=", 1)[1] for a in rest if a.startswith("--only=")), None)
    rest = [a for a in rest if not a.startswith("--only=")]
    kb = wikilib.resolve_root(rest[0] if rest else None)
    fixers = {"okf": okf_migrate, "index-fm": index_fm, "deprecate": deprecate,
              "review-date": review_date, "unindexed": unindexed, "stamp": stamp}
    if only and only not in fixers:
        print(f"lint-fix: no fixer named {only}; one of: {', '.join(fixers)}", file=sys.stderr)
        return 2
    n = sum(fn(kb, dry) for name, fn in fixers.items() if not only or name == only)
    print(f"FIXES={n}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
