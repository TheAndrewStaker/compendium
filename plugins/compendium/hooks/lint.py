#!/usr/bin/env python3
"""lint.py: the knowledge-base lint, every checker in one interpreter.

Behavior is lint.sh's (that file is now a thin wrapper around this one): the same checkers, the
same output, summary line, budgets, history and exit codes. Before, each checker started its own
Python; on Windows an interpreter start costs about 60-100 ms, and a lint ran a dozen of them.
Here each checker runs through runpy.run_path with sys.argv patched, its stdout and stderr
captured and SystemExit caught, so the checkers themselves stay unchanged scripts that also run
on their own.

Gates (fail the commit): broken links, unresolved commit-gate tokens, malformed frontmatter
YAML, duplicate keys / tabs / values cut at ' #', an enabled extension's gate failures or an
extension that could not run (fail closed), gitignored pages in content_dirs, and any advisory
counter that advisory_budgets limits. Everything else is advisory.

Environment: WIKI_LINT_GATE_ONLY=1 prints only lines that can fail the commit (and the
verdict), runs only checkers whose counter can gate, and writes no history. WIKI_CHECK_INDEX is
read by the checkers themselves.

Exit: 0 clean, 1 a gate failed, 2 a checker that must run could not (fail closed).
"""
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone

H = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, H)
import wikilib  # noqa: E402  (also pins UTF-8 on the real standard streams)

# Lint writes nothing the checkers read, so they can share one memo of the config, the file
# list and page texts (wikilib.enable_cache). Each checker imports this same module object.
wikilib.enable_cache()

CHECKERS = ("lint-core.py", "graph-check.py", "missed-links.py", "wanted-pages.py",
            "timestamp-drift.py", "rubber-stamp.py", "frontmatter-portability.py",
            "neighbor-scope.py", "vendor-check.py", "vocab-check.py", "ext.py")
CORE_ = ("f", "CORE ")
# The rule table: one row per counter, in summary order. (summary name, checker output, how to
# read the count, advisory_budgets name or None, the line prefix naming each finding, tier,
# what it means). Tiers: gate fails the commit; fix has a `wiki lint --fix` repair; report is
# advisory unless a budget gates it. `lint.py --rules` prints it.
RULES = (
    ("broken-links", "core", CORE_ + ("broken",), None, "  BROKEN ", "gate",
     "a relative link to a file that does not exist"),
    ("external", "core", CORE_ + ("external",), None, "  EXTERNAL ", "report",
     "links that leave the wiki root (never broken: the target belongs to another repo)"),
    ("external-missing", "core", CORE_ + ("extmissing",), "external_missing", "  EXTERNAL ",
     "report", "of those, targets absent on this machine right now"),
    ("ignored-targets", "core", CORE_ + ("ignored",), "ignored_targets",
     "  IGNORED-TARGET ", "report", "link targets git is set to ignore (present only for you)"),
    ("unresolved", "core", CORE_ + ("unresolved",), None, "  UNRESOLVED ", "gate",
     "an unresolved commit-gate token left in a page"),
    ("bad-yaml", "core", CORE_ + ("badyaml",), None, "  BADYAML ", "gate",
     "frontmatter that does not parse as YAML"),
    ("yaml-parse", "core", CORE_ + ("yamlold",), "yaml_parse", "  YAML-PARSE ", "report",
     "untouched pages whose frontmatter a YAML parser rejects (blocks once the page is edited)"),
    ("orphans", "core", CORE_ + ("orphan",), "orphan", "  ORPHAN ", "report",
     "a page nothing links to"),
    ("islands", "graph", ("islands",), "islands", "  ISLAND", "report",
     "pages in link components cut off from the main graph"),
    ("missed-links", "missed", ("r", "MISSED_LINKS="), "missed_links", "  MISSED-LINK ", "report",
     "a page names another page's title without linking it"),
    ("missed-links-added", "mla", ("r", "MISSED_LINKS_ADDED="), "missed_links_added",
     "  MISSED-LINK-ADDED ", "report", "missed links this change introduced"),
    ("no-type", "core", CORE_ + ("notype",), None, "  NO type: ", "report",
     "a page without the one required field, type:"),
    ("no-type-changed", "core", CORE_ + ("notypechanged",), "no_type_changed", "  NO-TYPE ",
     "report", "of those, pages this change writes (OKF skips an untyped page)"),
    ("stale", "core", CORE_ + ("stale",), None, "  STALE ", "report",
     "due a re-check: its stale_after date has passed (OKF 5.5)"),
    ("no-review-date", "core", CORE_ + ("noreviewdate",), "no_review_date", "  NO-REVIEW-DATE ",
     "fix", "an evergreen page with no stale_after (fix: wiki-fm stamp, or wiki lint --fix)"),
    ("collisions", "core", CORE_ + ("collision",), "collision", "  COLLISION ", "report",
     "one title or alias claimed by two pages"),
    ("unindexed", "core", CORE_ + ("unindexed",), "unindexed", "  UNINDEXED ", "fix",
     "a page missing from its folder's index.md (fix: add the row)"),
    ("missing-fields", "core", CORE_ + ("missingfield",), None, "  MISSING-FIELD ", "report",
     "a field type_requirements asks of this type is absent"),
    ("dead-ends", "core", CORE_ + ("deadend",), "deadend", "  DEADEND ", "report",
     "a content page with no outgoing wiki link"),
    ("nav-only", "core", CORE_ + ("navonly",), "nav_only", "  NAV-ONLY ", "report",
     "a page linked only from indexes and landmarks: no content page cites it "
     "(listed for pages this change writes; hooks/orphans.py lists all)"),
    ("oversize", "core", CORE_ + ("oversize",), "oversize", "  OVERSIZE ", "report",
     "a content page whose prose passed page_max_words (tables and code do not count)"),
    ("stale-pointers", "core", CORE_ + ("staleptr",), None, "  STALE-POINTER ", "report",
     "a live link to a superseded page"),
    ("chains", "core", CORE_ + ("chain",), None, "  CHAIN ", "report",
     "a superseded page superseded again"),
    ("wanted", "wanted", ("f", "WANTED=", "WANTED"), None, "  WANTED", "report",
     "red links ([[name]]) ranked by mentions: pages worth writing"),
    ("wikilinks", "wanted", ("f", "WANTED=", "WIKILINKS"), "wikilinks", "  WIKILINK ", "report",
     "a [[name]] that names an existing page: write it as a relative link (GitHub, link checks)"),
    ("drift", "drift", ("f", "DRIFT=", "DRIFT"), None, "  DRIFT", "report",
     "a page edited long after its reviewed:/timestamp:"),
    ("rubber-stamp", "rubber", ("f", "RUBBER-STAMP=", "RUBBER-STAMP"), "rubber_stamp",
     "  RUBBER-STAMP", "fix", "timestamp: bumped with no content change (fix: wiki fm stamp)"),
    ("dup-keys", "port", ("f", "PORT ", "dupkey"), None, "  PORT-DUPKEY ", "gate",
     "a frontmatter key given twice (parsers silently keep one)"),
    ("fm-tabs", "port", ("f", "PORT ", "tab"), None, "  PORT-TAB ", "gate",
     "tab indentation in frontmatter"),
    ("fm-hash", "port", ("f", "PORT ", "hash"), None, "  PORT-HASH ", "gate",
     "a value cut at ' #' (YAML reads the rest as a comment)"),
    ("ambig-yaml", "port", ("f", "PORT ", "ambig"), None, "  PORT-AMBIG", "report",
     "a value YAML may read as another type (yes, 1.0, a date)"),
    ("desc-quality", "port", ("f", "PORT ", "desc"), None, "  PORT-DESC", "report",
     "a description outside desc_max_chars or empty"),
    ("okf-status", "port", ("f", "PORT ", "status"), "okf_status", "  PORT-STATUS ", "report",
     "status: outside draft|stable|deprecated"),
    ("index-fm", "port", ("f", "PORT ", "indexfm"), "index_fm", "  PORT-INDEXFM ", "fix",
     "frontmatter on a subdirectory index.md (OKF 8: none; fix: wiki lint --fix)"),
    ("unknown-type", "vocab", ("f", "VOCAB ", "unknown_type"), "unknown_type",
     "  UNKNOWN-TYPE ", "report", "a type: outside the declared types list"),
    ("uncheckable-added", "vocab", ("f", "VOCAB ", "uncheckable_added"),
     "uncheckable_sources_added", "  UNCHECKABLE-ADDED ", "report",
     "a free-text synthesized_from entry this change added"),
    ("type-drift", "vocab", ("f", "VOCAB ", "type_drift"), "type_drift", "  TYPE-DRIFT ", "report",
     "two spellings of one type (note/notes, decision/decision-log); per-type rules see only one"),
    ("neighbors", "neigh", ("r", "NEIGHBORS="), None, "  NEIGHBOR ", "report",
     "pages linking to what changed, not edited with it: reconcile or leave (trailer)"),
    ("vendor", "vendor", ("r", "VENDOR="), None, "  VENDOR-", "report",
     "the wiki's engine copy differs from the plugin's"),
    ("index-blurb", "neigh", ("r", "INDEX_BLURB="), None, "  INDEX-BLURB ", "report",
     "a page's title or description changed but its index.md row did not"),
)
BUDGETS = ("orphan", "islands", "missed_links", "collision", "unindexed", "deadend",
           "external_missing", "ignored_targets", "rubber_stamp", "missed_links_added",
           "okf_status", "unknown_type", "uncheckable_sources_added", "wikilinks", "no_type_changed", "yaml_parse", "nav_only", "type_drift", "oversize", "index_fm", "no_review_date")
assert set(BUDGETS) == {r[3] for r in RULES if r[3]}


def value(text, how):
    """A rule's count from its checker's output, as lint.sh's sed read it ("" when absent)."""
    if how[0] == "islands":
        tail = rest(text, "COMPONENTS=")
        return tail.split(" ISLAND_NODES=", 1)[1] if " ISLAND_NODES=" in tail else ""
    if how[0] == "r":
        return rest(text, how[1])
    return field(text, how[1], how[2], *how[3:])
CORE_GATE = ("BROKEN", "UNRESOLVED", "BADYAML", "PORT-DUPKEY", "PORT-TAB", "PORT-HASH")


def run(script, *args):
    """Run one checker in this interpreter: (stdout, stderr, exit code)."""
    return wikilib.run_inprocess(os.path.join(H, script), *args)


def lines(text, prefix):
    return [ln for ln in text.split("\n") if ln.startswith(prefix)] if text else []


def field(text, start, key, end=False):
    """The number after ` key=` on the first line starting with `start`, as sed read it."""
    for ln in text.split("\n"):
        if ln.startswith(start):
            m = re.search((r"(?:^|\s|" + re.escape(start) + r")" if not end else r"\s")
                          + re.escape(key) + r"=(\d*)" + ("$" if end else ""), ln)
            return m.group(1) if m else ""
    return ""


def rest(text, prefix):
    for ln in text.split("\n"):
        if ln.startswith(prefix):
            return ln[len(prefix):]
    return ""


def main(argv):
    if argv[1:2] == ["--rules"]:
        for name, _, _, budget, prefix, tier, doc in RULES:
            print(f"{name:<20} {tier:<7} {prefix.strip() or '-':<18} "
                  f"{('budget ' + budget) if budget else '':<34} {doc}")
        return 0
    kb = argv[1] if len(argv) > 1 else (os.environ.get("CLAUDE_PLUGIN_OPTION_WIKI_ROOT")
                                        or os.environ.get("WIKI_ROOT") or "~/wiki")
    kb = os.path.expanduser(kb)
    if not os.path.isdir(kb):
        print(f"lint: wiki root not found: {kb}", file=sys.stderr)
        return 2
    tty = sys.stdout.isatty()
    C, R, G, Z = ("\033[36m", "\033[31m", "\033[32m", "\033[0m") if tty else ("", "", "", "")

    # An ABSENT checker is not an advisory that printed nothing: its counter would read "?"
    # and the run would look complete. A partial vendored copy did exactly that.
    missing = [c for c in CHECKERS if not os.path.isfile(os.path.join(H, c))]
    if missing:
        print(f"{R}FAIL{Z} (checkers missing from {H}: {' '.join(missing)})", file=sys.stderr)
        print(f'refresh the vendored engine: bin/wiki-vendor --install "{kb}"', file=sys.stderr)
        return 2

    gate_only = os.environ.get("WIKI_LINT_GATE_ONLY", "0") == "1"
    try:
        with open(os.path.join(kb, "wiki.config.json"), encoding="utf-8") as fh:
            cfg = json.load(fh)
        if not isinstance(cfg, dict):
            cfg = {}
    except (OSError, ValueError):
        cfg = {}
    limits = cfg.get("advisory_budgets") or {}
    limits = limits if isinstance(limits, dict) else {}
    # (bool is an int here on purpose: lint.sh always read `true` as a limit of 1)
    budgeted = {k for k, v in limits.items() if isinstance(v, int) and v >= 0}

    def needed(name):
        return not gate_only or name in budgeted

    core, core_err, core_rc = run("lint-core.py", kb)
    graph = run("graph-check.py", kb)[0] if needed("islands") else ""
    missed = run("missed-links.py", kb)[0] if needed("missed_links") else ""
    mla_out = run("missed-links.py", "--delta", kb)[0] if needed("missed_links_added") else ""
    rubber = run("rubber-stamp.py", kb)[0] if needed("rubber_stamp") else ""
    wanted = run("wanted-pages.py", kb)[0] if needed("wikilinks") else ""
    drift = neigh = vendor = ""
    if not gate_only:
        drift = run("timestamp-drift.py", kb)[0]
        neigh = run("neighbor-scope.py", kb)[0]
        vendor = run("vendor-check.py", kb)[0]
    port = run("frontmatter-portability.py", kb)[0]
    vocab = run("vocab-check.py", kb)[0] \
        if needed("unknown_type") or needed("uncheckable_sources_added") or needed("type_drift") else ""
    # Enabled extensions' check phase. It fails closed itself (exit 2) when an extension
    # crashes, omits its summary line, declares an unsupported api, or lacks a script.
    ext, ext_err, ext_rc = run("ext.py", "run", "check", kb)
    codes = run("ext.py", "gate-codes", kb)[0].split()

    # lint_on_request: counters this wiki reads as reports, not commit warnings. At a commit
    # their finding lines are left out (the summary still counts them); a lint run by hand
    # lists them. Never a gate rule or a budgeted counter: those must name their pages.
    asked = cfg.get("lint_on_request") or []
    asked = set(asked) if isinstance(asked, list) else set()
    quiet = tuple(r[4] for r in RULES
                  if r[0] in asked and r[4] and r[5] != "gate" and r[3] not in budgeted) \
        if os.environ.get("WIKI_CHECK_INDEX") == "1" else ()

    def listed(found):
        return [ln for ln in found if not ln.startswith(quiet)] if quiet else found

    stdout = sys.stdout
    if gate_only:
        # Only the lines that can fail the commit, so a blocked commit names its cause.
        gate = tuple(f"  {c} " for c in CORE_GATE + tuple(codes))
        for text in (core, port, ext):
            for ln in (text or "").split("\n"):
                if ln.startswith(gate):
                    print(ln)
        # Not a gate line: a note on the pages this commit writes (lint-core names only changed
        # pages unless asked), shown here because a page is untracked until wiki-commit stages it,
        # so this is the first run that can see it.
        for ln in (core or "").split("\n"):
            if ln.startswith("  NAV-ONLY "):
                print(ln)
        sys.stdout = open(os.devnull, "w", encoding="utf-8")

    def say(*parts):
        for p in parts:
            if p:
                print("\n".join(p) if isinstance(p, list) else p)

    try:
        say(f"{C}== knowledge-base lint =={Z}")
        if core_rc != 0:
            sys.stdout.flush()
            print(f"{R}FAIL{Z} (lint-core crashed; failing closed rather than passing blind):",
                  file=sys.stderr)
            sys.stderr.write(core_err)
            return 2
        say(*(listed(found) for found in (
            [ln for ln in core.split("\n") if not ln.startswith("CORE ")],
            lines(graph, "  ISLAND"), lines(missed, "  MISSED-LINK "),
            lines(mla_out, "  MISSED-LINK-ADDED"), lines(wanted, "  WANTED"),
            lines(wanted, "  WIKILINK "),
            lines(drift, "  DRIFT"), lines(rubber, "  RUBBER-STAMP"), lines(port, "  PORT-"),
            [ln for ln in (vocab or "").split("\n")
             if ln.startswith(("  UNKNOWN-TYPE ", "  UNCHECKABLE-ADDED "))],
            lines(neigh, "  NEIGHBOR"), lines(neigh, "  INDEX-BLURB"), lines(vendor, "  VENDOR-"))),
            lines(ext, "  "))

        src = {"core": core, "graph": graph, "missed": missed, "mla": mla_out, "wanted": wanted,
               "drift": drift, "rubber": rubber, "vendor": vendor, "port": port, "vocab": vocab,
               "neigh": neigh}
        v = {r[0]: value(src[r[1]], r[2]) for r in RULES}
        b, u, by = v["broken-links"], v["unresolved"], v["bad-yaml"]
        ext_counters, ext_fail, ext_values = "", 0, {}
        for ln in lines(ext, "EXT "):
            m = re.match(r"^EXT (\S+) fail=(\d+) warn=\d+(.*)$", ln)
            if not m:
                continue
            ext_fail += int(m.group(2))
            for tok in m.group(3).split(" "):
                mm = re.match(r"^([A-Za-z0-9_.-]*)=(\d*)$", tok)
                if mm:
                    ext_counters += f"  {mm.group(1)}:{mm.group(2)}"
                    # budgetable as <extension>.<counter> in advisory_budgets
                    ext_values[f"{m.group(1)}.{mm.group(1)}"] = mm.group(2)
        parts = []
        for name, *_ in RULES:
            if name == "external-missing":
                continue                 # shown with external, as external:<leaving>/<absent>
            shown = v[name] or ("-" if name == "missed-links-added" else "?")
            if name == "external":
                shown += "/" + (v["external-missing"] or "?")
            parts.append(f"{name}:{shown}")
        summary = "  ".join(parts) + ext_counters
        say(f"{C}== summary =={Z}  {summary}")
    finally:
        if gate_only:
            sys.stdout.close()
            sys.stdout = stdout

    if not gate_only:
        write_history(kb, summary)
    # Every failing category is reported, not only the first: an agent told only about a broken
    # link fixes it, then meets the orphan and unindexed lines it was never shown, with its one
    # fix attempt spent (found in a live Claude Code run). Exit 2 (could not judge) outranks 1.
    if not (b and u and by):
        print(f"{R}FAIL{Z} (could not read lint-core counts; failing closed)")
        return 2
    whys, rc = [], 0

    def fail(why, code=1):
        nonlocal rc
        whys.append(why)
        rc = max(rc, code)

    if int(b) or int(u) or int(by):
        fail("broken links, unresolved tokens, or malformed YAML frontmatter")
    dk, tb, hc = v["dup-keys"], v["fm-tabs"], v["fm-hash"]
    if dk and tb and (int(dk) or int(tb) or int(hc or 0)):
        fail("duplicate frontmatter keys, tab indentation, or a value cut at ' #' -- parsers "
             "silently drop data")
    if ext_rc != 0:
        sys.stderr.write(ext_err)
        fail("an enabled extension's check could not run; failing closed -- see above", 2)
    elif ext_fail:
        fail("; ".join(ln.split(" ", 2)[2] for ln in lines(ext, "EXT-FAILMSG ")
                       if len(ln.split(" ", 2)) == 3))
    large, limit_mb = large_files(kb)
    if large:
        print("\n".join(f"  LARGE-FILE {p} {mb:.3g} MB (limit {limit_mb:g} MB; move it to "
                        f"sources-media/, which git ignores, or raise large_file_mb)"
                        for p, mb in large))
        fail("files over large_file_mb would stay in git history for good")
    ignored = ignored_pages(kb, cfg)
    if ignored:
        print("\n".join(f"  IGNORED-PAGE {p}" for p in ignored))
        fail("wiki pages in content_dirs are gitignored, so they are never committed or linted")
    # Budgets: core's budgetable rules in BUDGETS order, then extension counters.
    values = {r[3]: v[r[0]] for r in RULES if r[3]}
    behind = {r[3]: (src[r[1]], r[4]) for r in RULES if r[3] and r[4]}
    values.update(ext_values)
    # A budget turns a counter into a gate, so a counter that could not be read (its checker
    # crashed or printed no count) must fail closed like the hard checks, never pass blind.
    unread = [n for n in BUDGETS if n in budgeted and not values[n].isdigit()]
    if unread:
        fail(f"budgeted counters could not be read: {', '.join(unread)}; their checker failed "
             f"-- failing closed; run lint on its own to see why", 2)
    over = [(n, values[n], limits[n]) for n in list(BUDGETS) + sorted(ext_values)
            if n in budgeted and values[n].isdigit() and int(values[n]) > limits[n]]
    if over:
        # Name the pages behind each exceeded counter (gate-only included), so a blocked commit
        # says what to fix, not only by how much.
        print("\n".join(f"  BUDGET {n}={val} limit={lim}" for n, val, lim in over))
        for n, _, _ in over:
            if n in behind:
                text, prefix = behind[n]
                say(lines(text, prefix))
        fail("configured advisory budget exceeded")
    if whys:
        print(f"{R}FAIL{Z} ({'; '.join(whys)})")
        return rc
    # Every check reads tracked files, so a page written this turn is invisible to a manual lint
    # until wiki-commit stages it: say so rather than let "OK" cover it (a new page's bad YAML
    # first showed at the commit, 2026-12-04). Not at the gate: there it is staged and checked.
    new = [] if os.environ.get("WIKI_CHECK_INDEX") == "1" else untracked_pages(kb)
    if new:
        print("\n".join(f"  NOT-YET-CHECKED {p} (untracked; wiki-commit checks it when it stages it)"
                        for p in new))
        print(f"{G}OK{Z} (hard checks clean on tracked pages; {len(new)} new page(s) not checked "
              f"until staged)")
        return 0
    print(f"{G}OK{Z} (hard checks clean; warnings advisory)")
    return 0


def write_history(kb, summary):
    """Maintenance history: one line per run, newest 200 kept, inside the git dir (machine
    local, never committed). Best-effort: it must never fail the lint."""
    try:
        gd = subprocess.run(["git", "-C", kb, "rev-parse", "--absolute-git-dir"],
                            capture_output=True, text=True).stdout.strip()
        d = os.path.join(gd, "compendium") if gd else os.path.join(kb, ".compendium")
        os.makedirs(d, exist_ok=True)
        path = os.path.join(d, "lint-history.tsv")
        ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        try:
            with open(path, encoding="utf-8") as fh:
                old = fh.read().splitlines()
        except OSError:
            old = []
        keep = (old + [f"{ts}\t{summary}"])[-200:]
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
            fh.write("\n".join(keep) + "\n")
        os.replace(tmp, path)
    except Exception:  # noqa: BLE001
        pass


def large_files(kb):
    """Files this change would add or modify that exceed large_file_mb. At the commit gate
    (WIKI_CHECK_INDEX=1) that is exactly what the index stages, so one held-back file never blocks
    the rest of a commit; a manual lint also counts untracked files git would pick up. Already
    committed files are not re-judged, so lowering the limit never blocks unrelated commits."""
    try:
        limit = float(wikilib.load_config(kb).get("large_file_mb") or 0)
    except (TypeError, ValueError):
        limit = 0
    if limit <= 0:
        return [], limit
    def git(*args):
        r = subprocess.run(["git", *args], cwd=kb, capture_output=True, text=True)
        return r.returncode, r.stdout
    if git("rev-parse", "--git-dir")[0] != 0:
        return [], limit
    if git("rev-parse", "--verify", "-q", "HEAD")[0] == 0:
        names = git("diff", "--cached", "--name-only", "-z", "--diff-filter=AM", "--no-renames",
                    "HEAD")[1]
    else:
        names = git("ls-files", "-z")[1]
    if os.environ.get("WIKI_CHECK_INDEX") != "1":
        names += git("ls-files", "-z", "--others", "--exclude-standard")[1]
    found = []
    for rel in sorted(set(f for f in names.split("\0") if f)):
        try:
            mb = os.path.getsize(os.path.join(kb, rel)) / (1024 * 1024)
        except OSError:
            continue
        if mb > limit:
            found.append((rel, mb))
    return found, limit


def untracked_pages(kb):
    """Untracked, not-ignored .md files under the content dirs: pages written but not yet staged."""
    dirs = wikilib.load_config(kb).get("content_dirs") or []
    if not dirs or not isinstance(dirs, list):
        return []
    r = subprocess.run(["git", "-C", kb, "rev-parse", "--git-dir"], capture_output=True)
    if r.returncode != 0:
        return []
    out = subprocess.run(["git", "ls-files", "-z", "--others", "--exclude-standard", "--", *dirs],
                         cwd=kb, capture_output=True, text=True, encoding="utf-8",
                         errors="replace").stdout
    return sorted(f for f in out.split("\0") if f.endswith(".md"))


def ignored_pages(kb, cfg):
    """A page (a .md carrying type:) inside a configured content dir that git ignores is never
    committed or linted (both iterate tracked files), with no other signal. The folders are the
    effective ones (core's defaults when the wiki does not set content_dirs)."""
    dirs = wikilib.load_config(kb).get("content_dirs") or []
    if not dirs or not isinstance(dirs, list):
        return []
    r = subprocess.run(["git", "-C", kb, "rev-parse", "--git-dir"], capture_output=True)
    if r.returncode != 0:
        return []
    out = subprocess.run(["git", "ls-files", "-z", "--others", "--ignored", "--exclude-standard",
                          "--", *dirs], cwd=kb, capture_output=True, text=True).stdout
    found = []
    for rel in sorted(f for f in out.split("\0") if f.endswith(".md")):
        try:
            with open(os.path.join(kb, rel), encoding="utf-8") as fh:
                head = fh.read(4096)
        except (OSError, UnicodeDecodeError):
            continue
        m = re.match(r"^---\n(.*?)\n---", head, re.S)
        if m and re.search(r"^type:\s*\S", m.group(1), re.M):
            found.append(rel)
    return found


def verdict_line(rc):
    """One stderr line that says why lint stopped, in the shared tool convention: `refused` when
    the wiki fails its gate, `error` when lint itself could not run (wiki-commit tells the two
    apart from it)."""
    if rc == 1:
        print("lint: refused, the wiki fails its gate (see above)", file=sys.stderr)
    elif rc == 2:
        print("lint: error: lint could not run to a verdict (see above); failing closed",
              file=sys.stderr)


if __name__ == "__main__":
    _rc = main(sys.argv)
    sys.stdout.flush()
    verdict_line(_rc)
    sys.exit(_rc)
