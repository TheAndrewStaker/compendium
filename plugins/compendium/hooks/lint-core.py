#!/usr/bin/env python3
"""Deterministic wiki lint, single-pass (fast). Checks: broken relative links, missing
type: frontmatter, commit-gate tokens, stale timestamps, orphan pages (no incoming link),
island pages (incoming links, but no path from the entry map), title/alias
collisions (two pages claiming the same name), pages missing from their dir's index.md,
per-type required frontmatter fields, dead-end pages (no outgoing wiki links), live
pages linking a superseded page, superseded pages chaining to superseded pages, and
links whose target sits outside the wiki root (counted, never gated -- see below), and
links to a file that exists on disk but git is configured to ignore, and nav-only pages (linked,
but only from navigation: an index or a landmark file, never from another content page).
Always exits 0; lint.sh decides the gate.

Link targets are judged against git, not against the working tree, wherever the answer
would otherwise differ per machine: the corpus, search and the graph are all built from
`git ls-files`, so a target the filesystem can answer for and git cannot is not part of
the wiki that anyone else receives.

Standalone: python3 hooks/lint-core.py [WIKI_ROOT]
Ends with a machine line (all counts on one line):
    CORE broken= unresolved= badyaml= notype= stale= orphan= collision= unindexed=
         missingfield= deadend= staleptr= chain= external= extmissing= ignored= navonly=
         oversize= noreviewdate= island= entrycfg=
"""
import datetime
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wikilib

KB = wikilib.resolve_root(sys.argv[1] if len(sys.argv) > 1 else None)
cfg = wikilib.load_config(KB)
STALE_DAYS = int(os.environ.get("STALE_DAYS", cfg["stale_days"]))
os.chdir(KB)
files = wikilib.git_files(KB)
# Every path git knows about, not just pages: a link target that exists on disk but is
# untracked is present for the author and absent for every clone, and search and the graph
# (both built from git ls-files) cannot see it either.
tracked = set(wikilib.git_files(KB, "*"))
today = datetime.date.today()

landmarks = set(cfg["landmark_files"])
type_exempt_files = landmarks | set(cfg["type_exempt_extra"]) | {"AGENTS.md", "CLAUDE.md"}
orphan_exempt_files = landmarks | set(cfg["orphan_exempt_extra"]) | {"AGENTS.md", "MEMORY.md", "README.md"}


# corpus_exclude is the one definition of what is not a page (graph and search use it too).
not_pages = tuple(cfg.get("corpus_exclude") or ()) + (".wiki/",)


def type_exempt(f, b):
    return (b in type_exempt_files or b in ("index.md", "log.md") or b.endswith("SKILL.md")
            or wikilib.is_memory(f) or f.startswith(("sources/", "commands/") + not_pages))


orphan_exempt_dirs = tuple(cfg["orphan_exempt_dirs"]) + ("archive/", "sources/", "commands/")
stale_exempt_dirs = tuple(cfg["stale_exempt_dirs"])
stale_cfg = dict(cfg, stale_days=STALE_DAYS)   # STALE_DAYS may come from the environment


def orphan_exempt(f, b):
    return (b in orphan_exempt_files or b.endswith("index.md") or b.endswith("SKILL.md")
            or wikilib.is_memory(f) or f.startswith(orphan_exempt_dirs + not_pages))


mdlink = re.compile(r"\]\(([^)]+)\)")
fence = re.compile(r"^\s*(```|~~~)")
keyline = re.compile(r"^([A-Za-z_][\w-]*):[ \t]*(.*)$")
issues, linked = [], set()
broken = unresolved = notype = notypechanged = stale = orphan = badyaml = collision = unindexed = 0
noreviewdate = 0
yamlold = 0
changed = wikilib.changed_paths(KB)
try:  # a real YAML parser when one is installed: OKF's one hard producer MUST is parseable YAML
    import yaml as _yaml
    _YAML_LOADER = getattr(_yaml, "CSafeLoader", _yaml.SafeLoader)
except ImportError:
    _yaml = None


def yaml_error(fm_text):
    """None when the frontmatter parses to a mapping (or no parser is installed), else a short
    reason. The stdlib heuristic (bad_yaml_keys) still runs everywhere; this is the exact check."""
    if _yaml is None:
        return None
    try:
        data = _yaml.load(fm_text, Loader=_YAML_LOADER)
    except _yaml.YAMLError as e:
        mark = getattr(e, "problem_mark", None)
        where = f"line {mark.line + 2}" if mark else "frontmatter"
        return f"{where}: {getattr(e, 'problem', None) or 'not valid YAML'}"
    return None if isinstance(data, dict) else "frontmatter is not a key: value mapping"
missingfield = deadend = staleptr = chain = external = extmissing = ignored = navonly = 0
oversize = 0
prose = {}          # file -> (prose words, share of body lines that are table rows)

content_dirs = tuple(cfg["content_dirs"])
collision_stop = {s.lower() for s in cfg["collision_exempt"]}
type_reqs = cfg["type_requirements"]
names = {}          # normalized title/alias -> (display, [pages claiming it])
dir_indexes = {}    # content dir -> [its index.md files]
index_targets = {}  # index file -> set of resolved link targets
page_targets = {}   # file -> set of resolved existing link targets
out_md = {}         # file -> count of outgoing wiki (.md) links
superseded = set()  # pages carrying the supersede token / superseded_by:
successor = {}      # superseded page -> the page its superseded_by: names (resolved)
ignore_candidates = {}  # existing-but-untracked link target -> [(source page, link text)]


def content_page(f, b):
    return (f.startswith(content_dirs) and b != "index.md"
            and not f.endswith(".base") and not wikilib.is_memory(f))


fm_aliases = wikilib.fm_aliases


def bad_yaml_keys(fm_text):
    """Flag frontmatter keys whose value OPENS a flow collection ([..] / {..}) but is malformed
    — the common breakage: a markdown link as a value (`related: [x](../x.md)`) or unbalanced
    brackets, both of which make the whole frontmatter invalid YAML (breaks Obsidian + any parser).
    Deterministic, stdlib-only, conservative: a valid flow sequence like `tags: [a, b]` passes;
    the fix is to quote the value or use a proper YAML list."""
    lines = fm_text.split("\n")
    bad, i = [], 0
    while i < len(lines):
        m = keyline.match(lines[i])
        if not m:
            i += 1
            continue
        key, val = m.group(1), m.group(2).strip()
        if val[:1] in ("[", "{"):
            openc = val[0]
            closec = "]" if openc == "[" else "}"
            acc, j = val, i
            # join continuation lines (a multi-line flow collection) until brackets balance
            while acc.count(openc) > acc.count(closec) and j + 1 < len(lines) \
                    and not keyline.match(lines[j + 1]) and lines[j + 1].strip():
                j += 1
                acc += " " + lines[j].strip()
            acc = wikilib.strip_yaml_comment(acc).strip()
            if acc.count(openc) != acc.count(closec) or not acc.endswith(closec):
                bad.append(key)
            i = j + 1
            continue
        i += 1
    return bad

for f in files:
    try:
        text = wikilib.read(KB, f)
    except OSError:
        continue
    d = os.path.dirname(f)
    b = os.path.basename(f)
    # sources/ is the immutable raw layer: its links belong to the origin document, not to
    # this wiki, and the staging contract forbids editing it. Gating them would mean a web
    # capture with root-relative assets blocks every commit with no legal fix. Links FROM
    # raw sources still resolve for inbound-link purposes; only the failure is not ours.
    raw_layer = f.startswith("sources/")
    is_index = b == "index.md" and f.startswith(content_dirs)
    body = re.sub(r"\A---\n.*?\n---\n", "", text, count=1, flags=re.S)
    body = re.sub(r"(?ms)^```.*?^```", "", body)
    rows = [ln for ln in body.splitlines() if ln.strip()]
    table = [ln for ln in rows if ln.lstrip().startswith("|")]
    prose[f] = (sum(len(ln.split()) for ln in rows if not ln.lstrip().startswith("|")),
                len(table) / len(rows) if rows else 0.0)
    if is_index:
        for cd in content_dirs:
            if f.startswith(cd):
                dir_indexes.setdefault(cd, []).append(f)
    in_fence = False
    for line in text.split("\n"):
        if fence.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for m in mdlink.finditer(re.sub(r"`[^`]*`", "", line)):
            t = wikilib.link_dest(m.group(1))   # "" for a whitespace-only [x](  )
            if not t or t.startswith(("http://", "https://", "mailto:", "tel:", "ftp:")):
                continue
            tgt = t.lstrip("/") if t.startswith("/") else os.path.normpath(os.path.join(d, t)).replace(os.sep, "/")
            if tgt.startswith("../"):
                # Target sits outside the wiki root, so whether it resolves is decided by a
                # sibling repo's checked-out branch, or by whether this machine cloned that
                # repo at all. Gating on that makes the commit gate non-deterministic: the
                # same commit passes here and fails there. Counted, never gated, and kept out
                # of `linked`/`page_targets`/`out_md` so no other check inherits the variance.
                # `external` derives from content alone; `extmissing` is only this filesystem's
                # answer right now, which is why it is advisory.
                if not raw_layer:
                    external += 1
                    if not os.path.exists(tgt):
                        issues.append(f"  EXTERNAL {f} -> {t} (outside the wiki root; absent here, so unverifiable)")
                        extmissing += 1
                continue
            if t.endswith(".md"):
                out_md[f] = out_md.get(f, 0) + 1
            if os.path.exists(tgt):
                if not raw_layer and tgt not in tracked and not os.path.isdir(tgt):
                    # Candidate only. A page written earlier this turn is untracked too, and
                    # becomes tracked at the next commit; the defect is a target git is
                    # configured to IGNORE, which no commit will ever pick up. Resolved in
                    # one batch below rather than a check-ignore call per link.
                    ignore_candidates.setdefault(tgt, []).append((f, t))
                if tgt != f:   # a link to itself is no citation (and no reason to keep a page)
                    linked.add(tgt)
                page_targets.setdefault(f, set()).add(tgt)
                if is_index:
                    index_targets.setdefault(f, set()).add(tgt)
            elif not raw_layer:
                issues.append(f"  BROKEN LINK {f} -> {t}")
                broken += 1
    if re.search(r"(?im)^\s*(Status:\s*Unresolved|Contradiction severity:\s*hard)", text):
        issues.append(f"  UNRESOLVED {f}")
        unresolved += 1
    fmblock = re.match(r"^---\n(.*?)\n---", text, re.S)
    if wikilib.supersede_marker(text):
        superseded.add(f)
        sb = re.search(r"(?m)^superseded_by:[ \t]*['\"]?([^'\"\s#]+)", fmblock.group(1)) if fmblock else None
        if sb:
            v = sb.group(1)
            successor[f] = (v.lstrip("/") if v.startswith("/")
                            else os.path.normpath(os.path.join(d, v)).replace(os.sep, "/"))
    # collect the names (title + aliases) each content page claims, for the collision check
    if fmblock and content_page(f, b):
        claimed = set()
        tm = re.search(r"^title:\s*(.+)$", fmblock.group(1), re.M)
        if tm:
            claimed.add(tm.group(1).strip().strip("'\""))
        claimed.update(fm_aliases(fmblock.group(1)))
        for name in claimed:
            norm = re.sub(r"\s+", " ", name).strip().lower()
            if len(norm) >= 3 and norm not in collision_stop:
                names.setdefault(norm, (name, []))[1].append(f)
    # per-type required frontmatter (Wikidata-style constraint: a hint, not a gate)
    if fmblock and content_page(f, b):
        tv = re.search(r"^type:\s*(\S+)", fmblock.group(1), re.M)
        for field in (type_reqs.get(tv.group(1), []) if tv else []):
            # an OKF field is also met by its legacy name, and the reverse, until migrated
            alts = {field} | {k for k, v in wikilib.LEGACY_KEYS.items() if v == field} \
                | ({wikilib.LEGACY_KEYS[field]} if field in wikilib.LEGACY_KEYS else set())
            if not any(re.search(rf"^{re.escape(a)}:\s*\S", fmblock.group(1), re.M) for a in alts):
                issues.append(f"  MISSING-FIELD {f} (type {tv.group(1)} expects {field}:)")
                missingfield += 1
    # malformed-YAML frontmatter (checked on every file that has a frontmatter block)
    if fmblock:
        heuristic = bad_yaml_keys(fmblock.group(1))
        for k in heuristic:
            issues.append(f"  BADYAML {f} (key '{k}': flow value not valid YAML -- quote it or use a list)")
            badyaml += 1
        why = None if heuristic else yaml_error(fmblock.group(1))
        if why and f in changed:
            issues.append(f"  BADYAML {f} ({why}; a value starting with a quote must end with it -- "
                          "wrap the whole value in single quotes, doubling any ' inside)")
            badyaml += 1
        elif why:   # an untouched page: reported, never blocks someone else's commit
            issues.append(f"  YAML-PARSE {f} ({why}; OKF readers and the export skip this page)")
            yamlold += 1
    if not type_exempt(f, b):
        if not (fmblock and re.search(r"^type:\s*\S", fmblock.group(1), re.M)):
            issues.append(f"  NO type: {f}")
            notype += 1
            if f in changed:
                issues.append(f"  NO-TYPE {f} (written in this change; add type:, e.g. concept, "
                              "entity, notes, analysis, decision-log, reference, draft)")
                notypechanged += 1
    why = wikilib.stale_reason(text, f, stale_cfg, today) if fmblock else ""
    if why:
        issues.append(f"  STALE {f} ({why})")
        stale += 1
    if fmblock and wikilib.owes_review_date(text, f, stale_cfg) \
            and not (wikilib.frontmatter_value(fmblock.group(1), "stale_after") or "").strip():
        issues.append(f"  NO-REVIEW-DATE {f} (an evergreen page with no stale_after, so nothing "
                      "says when it is due a re-check; fix: wiki-fm stamp, or wiki lint --fix)")
        noreviewdate += 1

# A link target git is configured to ignore resolves for whoever wrote it and for nobody
# else: it is absent from every clone, and search and the graph cannot see it either, since
# both are built from git ls-files. An allowlist .gitignore missing a re-include for a
# populated directory is the usual cause. One batched check-ignore, not one call per link.
if ignore_candidates:
    proc = subprocess.run(["git", "check-ignore", "--stdin"], cwd=KB, input="\n".join(ignore_candidates),
                          capture_output=True, text=True)
    for tgt in proc.stdout.splitlines():
        for f, t in ignore_candidates.get(tgt.strip(), ()):
            issues.append(f"  IGNORED-TARGET {f} -> {t} (git is set to ignore it, so no commit "
                          f"can pick it up; absent from every clone and invisible to search)")
            ignored += 1

list_exempt = os.environ.get("WIKI_LINT_LIST_EXEMPT") == "1"
for f in files:
    if orphan_exempt(f, os.path.basename(f)):
        if list_exempt and f not in linked:
            issues.append(f"  EXEMPT-UNLINKED {f}")
        continue
    if f not in linked:
        issues.append(f"  ORPHAN {f}")
        orphan += 1

# island: a page that HAS incoming links (so it is no orphan) but cannot be reached by following
# links forward from the entry map (entry_pages, default KNOWLEDGE.md). It is the same graph the
# orphan check reads: page_targets, the navigable relative links to tracked pages (no
# [[wikilinks]], which the wikilinks rule asks authors to replace). The walk passes through every
# corpus page, exempt ones included (an index, a landmark, an archive or superseded page); raw
# sources and the other corpus exclusions stay outside it. Only a page that could be an ORPHAN
# can be an ISLAND, and never both. A wiki without the default map that does not set
# entry_pages keeps the undirected check: a page outside the largest linked cluster.
island = entrycfg = 0
file_set = set(files)
corpus = set(wikilib.corpus_files(KB, cfg))

def _node(t):
    # A link to a folder ([analyses/](analyses/), [the root](./)) leads a reader to that
    # folder's index.md, so the walk follows it there.
    if os.path.isdir(t):
        idx = "index.md" if t in (".", "") else f"{t}/index.md"
        return idx if idx in corpus else t
    return t


edges = {f: {n for n in (_node(t) for t in page_targets.get(f, ())) if n in corpus and n != f}
         for f in corpus}
entries = cfg.get("entry_pages")
explicit = wikilib.config_sets(KB, "entry_pages")
roots, reach, entry_name = [], None, ""
if not (isinstance(entries, list) and entries and all(isinstance(e, str) and e.strip() for e in entries)):
    issues.append("  CONFIG entry_pages must be a non-empty list of wiki-root-relative page paths")
    entrycfg += 1
else:
    for e in entries:
        p = e.strip().lstrip("/")
        p = os.path.normpath(p).replace(os.sep, "/")
        if p in file_set:
            roots.append(p)
        elif explicit:
            issues.append(f"  CONFIG entry_pages names {e}, which is not a tracked page")
            entrycfg += 1
if roots and not entrycfg:
    reach, stack = set(roots), list(roots)
    while stack:
        for t in edges.get(stack.pop(), ()):
            if t not in reach:
                reach.add(t)
                stack.append(t)
    entry_name = " or ".join(roots)
elif not explicit and not entrycfg:
    # Fallback: undirected components over the same edges; the largest is the main graph.
    und = {f: set() for f in corpus}
    for f, ts in edges.items():
        for t in ts:
            und[f].add(t)
            und[t].add(f)
    seen, best = set(), set()
    for f in sorted(corpus):
        if f in seen:
            continue
        comp, stack = {f}, [f]
        seen.add(f)
        while stack:
            for t in und[stack.pop()]:
                if t not in seen:
                    seen.add(t)
                    comp.add(t)
                    stack.append(t)
        if len(comp) > len(best):
            best = comp
    reach = best
if reach is not None:
    for f in sorted(files):
        if f in linked and f not in reach and not orphan_exempt(f, os.path.basename(f)):
            why = (f"no path from {entry_name}" if entry_name
                   else "outside the largest linked cluster; no entry map to start from")
            issues.append(f"  ISLAND {f} (has incoming links, but {why})")
            island += 1

# collision: the same title/alias claimed by more than one content page breaks
# "one home per fact" (and makes search/alias resolution ambiguous). Advisory.
for norm in sorted(names):
    disp, pages = names[norm]
    if len(set(pages)) > 1:
        issues.append(f"  COLLISION \"{disp}\" -> {', '.join(sorted(set(pages)))}")
        collision += 1

# index drift: every content page should be reachable from an index.md of its own
# type-dir (Ingest contract step 4). Dirs without any index.md are skipped. Advisory.
for cd, idxs in sorted(dir_indexes.items()):
    reachable = set()
    for idx in idxs:
        reachable |= index_targets.get(idx, set())
    for f in files:
        if content_page(f, os.path.basename(f)) and f.startswith(cd) and f not in reachable:
            issues.append(f"  UNINDEXED {f} (not linked from an index.md under {cd})")
            unindexed += 1

# dead end: a content page with zero outgoing wiki links contributes nothing to the
# graph; a weak-crosslink signal for reflect. Advisory.
def pointer_with_target(text):
    """An engine-typed page (external-pointer) that names its target: resource, or legacy remote_url."""
    if (wikilib.frontmatter_value(text, "type") or "").strip("'\"") not in wikilib.ENGINE_TYPES:
        return False
    return any((wikilib.frontmatter_value(text, k) or "").strip().strip("'\"")
               for k in ("resource", "remote_url"))


for f in files:
    if content_page(f, os.path.basename(f)) and f not in superseded and not out_md.get(f) \
            and not pointer_with_target(wikilib.read(KB, f)):
        issues.append(f"  DEADEND {f} (no outgoing wiki links)")
        deadend += 1

# oversize: a content page whose prose outgrew one subject. An agent reads a page whole, so a
# 17k-word page costs ~23k tokens for any one fact in it, and search ranks the whole page for every
# subject it mentions. Prose only: table rows and code blocks do not count, and a page that is
# mostly table is data (a catalogue), scaled by content, never flagged. Advisory; 0 turns it off.
max_words = cfg.get("page_max_words", 8000)
max_words = max_words if isinstance(max_words, int) and not isinstance(max_words, bool) else 8000
for f in files:
    words, table_share = prose.get(f, (0, 0.0))
    if (max_words > 0 and content_page(f, os.path.basename(f)) and f not in superseded
            and table_share < 0.5 and words > max_words):
        issues.append(f"  OVERSIZE {f} ({words} words of prose, over page_max_words {max_words}; "
                      f"split it by subject (merge-split), or move dated history to archive/)")
        oversize += 1

# nav-only: a content page that is linked, but only from navigation (an index.md, a landmark such
# as STATE or KNOWLEDGE, a journal or archive page): no other content page cites it. The orphan
# gate is met by one index line, so it proves a page can be found, not that the pages about its
# subject point to it. A superseded page and a reflection log (a process record) are left out,
# as targets and as citers: a reflection log links every page it scoped, so counting it would
# clear the finding the moment reflect looked at the page (Wikipedia's orphan rule likewise
# ignores talk and project pages and redirects). Advisory; the per-page line is printed only for
# a page this change writes (an author can act on it while the subject is in hand) and names the
# content pages it links to, the first places to look for a sentence that covers it; the count
# covers the wiki; hooks/orphans.py lists all.
reflection_log = re.compile(r"^analyses/reflection-\d{4}-\d{2}-\d{2}[^/]*\.md$")


def citer(src):
    b = os.path.basename(src)
    return (content_page(src, b) and not orphan_exempt(src, b) and src not in superseded
            and not reflection_log.match(src))


# Every NAV-ONLY page is listed (not only changed ones) when hooks/orphans.py or reflect-scope.py
# asks (WIKI_LINT_LIST_NAV=1).
list_nav = os.environ.get("WIKI_LINT_LIST_NAV") == "1"


cited_by = {}
for src, tgts in page_targets.items():
    if citer(src):
        for t in tgts:
            if t != src:
                cited_by.setdefault(t, set()).add(src)
for f in files:
    b = os.path.basename(f)
    if (content_page(f, b) and not orphan_exempt(f, b) and f in linked and f not in superseded
            and not reflection_log.match(f) and not cited_by.get(f)):
        navonly += 1
        if f in changed or list_nav:
            near = sorted(t for t in page_targets.get(f, ())
                          if t != f and t.endswith(".md") and citer(t))
            hint = f"; it links to {', '.join(near)}" if near else ""
            # Conditional on purpose: an agent treats a lint line as something to clear, and an
            # unconditional "cite it" is where a forced, meaningless link would come from.
            issues.append(f"  NAV-ONLY {f} (linked only from navigation; if a page's text already "
                          f"covers its subject, link it at that sentence; otherwise leave it{hint})")

# supersede hygiene: live content should link the successor, not the superseded page;
# and a superseded page's pointer should not target another superseded page. Advisory.
for f in files:
    for t in sorted(page_targets.get(f, ())):
        if t not in superseded:
            continue
        if f in superseded:
            issues.append(f"  CHAIN {f} -> {t} (superseded points at superseded; collapse the chain)")
            chain += 1
        elif content_page(f, os.path.basename(f)):
            # Naming what was superseded is fine when the page also links the successor, or is
            # it ("What this supersedes: ..."): the reader is sent on, and history stays readable.
            nxt = successor.get(t)
            if nxt and (nxt == f or nxt in page_targets.get(f, ())):
                continue
            issues.append(f"  STALE-POINTER {f} -> {t} (superseded; link the successor)")
            staleptr += 1

for line in issues:
    print(line)
print(f"CORE broken={broken} unresolved={unresolved} badyaml={badyaml} notype={notype} "
      f"notypechanged={notypechanged} yamlold={yamlold} "
      f"stale={stale} orphan={orphan} collision={collision} unindexed={unindexed} "
      f"missingfield={missingfield} deadend={deadend} staleptr={staleptr} chain={chain} "
      f"external={external} extmissing={extmissing} ignored={ignored} navonly={navonly} oversize={oversize} "
      f"noreviewdate={noreviewdate} island={island} entrycfg={entrycfg}")
