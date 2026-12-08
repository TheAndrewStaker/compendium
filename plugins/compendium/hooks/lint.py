#!/usr/bin/env python3
"""lint.py: the knowledge-base lint, every checker in one interpreter.

Behavior is lint.sh's (that file is now a thin wrapper around this one): the same checkers, the
same output, summary line, history and exit codes. Before, each checker started its own
Python; on Windows an interpreter start costs about 60-100 ms, and a lint ran a dozen of them.
Here each checker runs through runpy.run_path with sys.argv patched, its stdout and stderr
captured and SystemExit caught, so the checkers themselves stay unchanged scripts that also run
on their own.

Every rule either refuses the commit or is scheduled:
- refuses: broken links, unresolved commit-gate tokens, malformed frontmatter YAML, duplicate
  keys / tabs / values cut at ' #', an enabled extension's gate failures or an extension that
  could not run (fail closed), gitignored pages in content_dirs, large files, session-context
  providers without a ceiling in context_blocks (when the wiki sets it), and every error
  rule, except on a page lint_skip in wiki.config.json names for that rule;
- scheduled (`lint.py --scheduled [--since REV] ROOT`): findings a date or another page's
  change can create with no edit to the page, for a daily job, never shown at a commit.
`lint.py --baseline ROOT` lists in lint_skip the pages that fail an error rule today, so a
backlog found when the gate is first turned on stops blocking and each page still has to be fixed
to leave the list.

Environment: WIKI_LINT_GATE_ONLY=1 prints only lines that can fail the commit (and the
verdict) and writes no history. WIKI_CHECK_INDEX is read by the checkers themselves.

Exit: 0 clean, 1 a gate failed, 2 a checker that must run could not (fail closed).
"""
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone

H = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, H)
import wikilib  # noqa: E402  (also pins UTF-8 on the real standard streams)

# Lint writes nothing the checkers read, so they can share one memo of the config, the file
# list and page texts (wikilib.enable_cache). Each checker imports this same module object.
wikilib.enable_cache()

CHECKERS = ("lint-core.py", "missed-links.py", "wanted-pages.py",
            "frontmatter-portability.py", "neighbor-scope.py", "vendor-check.py",
            "vocab-check.py", "ext.py")
CORE_ = ("f", "CORE ")
# The rule table: one row per counter, in summary order. (summary name, checker output, how to
# read the count, limit name or None, the line prefix naming each finding, tier, what it means).
# Tiers: gate and error both refuse the commit, in every wiki; there is no warning tier. An
# error differs from a gate in one way: `lint_skip` in wiki.config.json may name pages a rule
# passes over ({"oversize": ["analyses/long.md"]}), for a backlog found when the gate is first
# turned on (`lint.py --baseline` writes today's). An entry whose page no longer fails the rule
# is itself refused, so the list only shrinks. scheduled rules can become true with no edit to
# the page (a date passes, another page changes), so no commit owns them: `lint.py --scheduled`
# lists them for a daily job. `lint.py --rules` prints the table.
RULES = (
    ("broken-links", "core", CORE_ + ("broken",), None, "  BROKEN ", "gate",
     "a relative link to a file that does not exist"),
    ("ignored-targets", "core", CORE_ + ("ignored",), "ignored_targets",
     "  IGNORED-TARGET ", "error", "link targets git is set to ignore (present only for you)"),
    ("unresolved", "core", CORE_ + ("unresolved",), None, "  UNRESOLVED ", "gate",
     "an unresolved commit-gate token left in a page"),
    ("bad-yaml", "core", CORE_ + ("badyaml",), None, "  BADYAML ", "gate",
     "frontmatter that does not parse as YAML"),
    ("orphans", "core", CORE_ + ("orphan",), "orphan", "  ORPHAN ", "error",
     "a page nothing links to"),
    ("islands", "core", CORE_ + ("island",), "islands", "  ISLAND ", "error",
     "a page with incoming links but no path from the entry map (entry_pages)"),
    ("missed-links-added", "mla", ("r", "MISSED_LINKS_ADDED="), "missed_links_added",
     "  MISSED-LINK-ADDED ", "error", "this change names another page's title without linking it"),
    ("no-type-changed", "core", CORE_ + ("notypechanged",), "no_type_changed", "  NO-TYPE ",
     "error", "a page this change writes has no type: (OKF skips an untyped page)"),
    ("no-review-date", "core", CORE_ + ("noreviewdate",), "no_review_date", "  NO-REVIEW-DATE ",
     "error", "an evergreen page with no stale_after (fix: wiki-fm stamp, or wiki lint --fix)"),
    ("unindexed", "core", CORE_ + ("unindexed",), "unindexed", "  UNINDEXED ", "error",
     "a page missing from its folder's index.md (fix: add the row)"),
    ("missing-fields", "core", CORE_ + ("missingfield",), "missing_fields", "  MISSING-FIELD ",
     "error", "a field type_requirements asks of this type is absent"),
    ("oversize", "core", CORE_ + ("oversize",), "oversize", "  OVERSIZE ", "error",
     "a content page whose prose passed page_max_words (tables and code do not count)"),
    ("chains", "core", CORE_ + ("chain",), "chains", "  CHAIN ", "error",
     "a superseded page superseded again"),
    ("wikilinks", "wanted", ("f", "WANTED=", "WIKILINKS"), "wikilinks", "  WIKILINK ", "error",
     "a [[name]] that names an existing page: write it as a relative link (GitHub, link checks)"),
    ("dup-keys", "port", ("f", "PORT ", "dupkey"), None, "  PORT-DUPKEY ", "gate",
     "a frontmatter key given twice (parsers silently keep one)"),
    ("fm-tabs", "port", ("f", "PORT ", "tab"), None, "  PORT-TAB ", "gate",
     "tab indentation in frontmatter"),
    ("fm-hash", "port", ("f", "PORT ", "hash"), None, "  PORT-HASH ", "gate",
     "a value cut at ' #' (YAML reads the rest as a comment)"),
    ("ambig-yaml", "port", ("f", "PORT ", "ambig"), "ambig_yaml", "  PORT-AMBIG", "error",
     "a value YAML may read as another type (yes, 1.0, a date)"),
    ("desc-quality", "port", ("f", "PORT ", "desc"), "desc_quality", "  PORT-DESC", "error",
     "a description outside desc_max_chars or empty"),
    ("okf-status", "port", ("f", "PORT ", "status"), "okf_status", "  PORT-STATUS ", "error",
     "status: outside draft|stable|deprecated"),
    ("index-fm", "port", ("f", "PORT ", "indexfm"), "index_fm", "  PORT-INDEXFM ", "error",
     "frontmatter on a subdirectory index.md (OKF 8: none; fix: wiki lint --fix)"),
    ("unknown-type", "vocab", ("f", "VOCAB ", "unknown_type"), "unknown_type",
     "  UNKNOWN-TYPE ", "error", "a type: outside the declared types list"),
    ("uncheckable-added", "vocab", ("f", "VOCAB ", "uncheckable_added"),
     "uncheckable_sources_added", "  UNCHECKABLE-ADDED ", "error",
     "a free-text source entry this change added"),
    ("stale", "core", CORE_ + ("stale",), None, "  STALE ", "scheduled",
     "due a re-check: its stale_after date has passed (OKF 5.5)"),
    ("collisions", "core", CORE_ + ("collision",), None, "  COLLISION ", "scheduled",
     "one title or alias claimed by two pages"),
    ("stale-pointers", "core", CORE_ + ("staleptr",), None, "  STALE-POINTER ", "scheduled",
     "a live link to a superseded page"),
    ("neighbors", "neigh", ("r", "NEIGHBORS="), None, "  NEIGHBOR ", "scheduled",
     "pages linking to what changed, not edited with it"),
    ("index-blurb", "neigh", ("r", "INDEX_BLURB="), None, "  INDEX-BLURB ", "scheduled",
     "a page's title or description changed but its index.md row did not"),
    ("vendor", "vendor", ("r", "VENDOR="), None, "  VENDOR-", "scheduled",
     "the wiki's engine copy differs from the plugin's"),
)
ERRORS = tuple(r for r in RULES if r[5] == "error")
SCHEDULED = tuple(r for r in RULES if r[5] == "scheduled")
# Rules that judge only what the current change adds: there is no backlog to skip.
CHANGE_ONLY = ("missed-links-added", "no-type-changed", "uncheckable-added")
SKIPPABLE = tuple(r[0] for r in ERRORS if r[0] not in CHANGE_ONLY)


def finding_page(line, prefix):
    """The page a finding line names: the path after the rule's prefix, up to its .md (a path
    may hold spaces, so the first word is not enough)."""
    rest_ = line[len(prefix):].strip()
    m = re.match(r"(.*?\.md)(?=\s|$)", rest_)
    return m.group(1) if m else (rest_.split() or [""])[0]


def read_skip(cfg):
    """lint_skip as {rule: set(pages)}, plus the entries that cannot mean anything."""
    raw, skip, bad = cfg.get("lint_skip"), {}, []
    if raw is None:
        return skip, bad
    if not isinstance(raw, dict):
        return skip, ["lint_skip must be an object of rule name to a list of page paths"]
    for rule, pages in raw.items():
        if rule in CHANGE_ONLY:
            bad.append(f"{rule} judges only what a change adds, so it takes no skip entries")
        elif rule not in SKIPPABLE:
            bad.append(f"{rule} is not an error rule (lint.py --rules lists them)")
        elif not (isinstance(pages, list) and all(isinstance(x, str) for x in pages)):
            bad.append(f"{rule} must be a list of page paths")
        else:
            skip[rule] = set(pages)
    return skip, bad


def value(text, how):
    """A rule's count from its checker's output, as lint.sh's sed read it ("" when absent)."""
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
        for name, _, _, _, prefix, tier, doc in RULES:
            print(f"{name:<20} {tier:<9} {prefix.strip() or '-':<18} {doc}")
        return 0
    args = list(argv[1:])
    scheduled, baseline, since = "--scheduled" in args, "--baseline" in args, None
    if "--since" in args:
        i = args.index("--since")
        if i + 1 >= len(args):
            print("lint: --since needs a revision", file=sys.stderr)
            return 2
        since = args[i + 1]
        del args[i:i + 2]
    args = [a for a in args if a not in ("--scheduled", "--baseline")]
    kb = args[0] if args else (os.environ.get("CLAUDE_PLUGIN_OPTION_WIKI_ROOT")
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
    # The skip list comes from the same snapshot as the pages: at the commit gate that is the
    # staged config (wikilib.load_config), so an uncommitted edit to it cannot pass a commit.
    try:
        seen_cfg = wikilib.load_config(kb)
    except Exception:  # noqa: BLE001 -- an unreadable config is reported by the checkers
        seen_cfg = cfg
    skip, skip_bad = read_skip(seen_cfg)

    core, core_err, core_rc = run("lint-core.py", kb)
    if scheduled:
        return scheduled_report(kb, core, core_rc, core_err, since)
    mla_out = run("missed-links.py", "--delta", kb)[0]
    wanted = run("wanted-pages.py", kb)[0]
    port = run("frontmatter-portability.py", kb)[0]
    vocab = run("vocab-check.py", kb)[0]
    # Enabled extensions' check phase. It fails closed itself (exit 2) when an extension
    # crashes, omits its summary line, declares an unsupported api, or lacks a script.
    ext, ext_err, ext_rc = run("ext.py", "run", "check", kb)
    codes = run("ext.py", "gate-codes", kb)[0].split()
    shown = tuple(r[4] for r in RULES if r[5] != "scheduled" and r[1] == "core")

    stdout = sys.stdout
    if gate_only:
        # Only the lines that can fail the commit, so a blocked commit names its cause.
        gate = tuple(f"  {c} " for c in CORE_GATE + tuple(codes))
        for text in (core, port, ext):
            for ln in (text or "").split("\n"):
                if ln.startswith(gate):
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
        src = {"core": core, "mla": mla_out, "wanted": wanted, "port": port,
               "vocab": vocab}
        v = {r[0]: value(src[r[1]], r[2]) for r in RULES if r[5] != "scheduled"}
        # A page lint_skip names is passed over by that rule: its finding is not printed and
        # not counted. `left` keeps what still fails, `unused` the entries nothing matched.
        hidden, left, unused = set(), {}, []
        for r in ERRORS:
            found = lines(src[r[1]], r[4])
            named = skip.get(r[0], set())
            gone = [ln for ln in found if finding_page(ln, r[4]) in named]
            if baseline:
                gone = []
            hidden.update(gone)
            left[r[0]] = [ln for ln in found if ln not in gone]
            if v[r[0]].isdigit():
                v[r[0]] = str(max(0, int(v[r[0]]) - len(gone)))
            unused += [(r[0], pg) for pg in sorted(named - {finding_page(ln, r[4]) for ln in found})]

        def keep(text, prefix):
            return [ln for ln in lines(text, prefix) if ln not in hidden]

        say([ln for ln in core.split("\n") if ln.startswith(shown) and ln not in hidden],
            keep(mla_out, "  MISSED-LINK-ADDED"),
            keep(wanted, "  WIKILINK "), keep(port, "  PORT-"),
            [ln for ln in (vocab or "").split("\n")
             if ln.startswith(("  UNKNOWN-TYPE ", "  UNCHECKABLE-ADDED ")) and ln not in hidden],
            lines(ext, "  "))

        b, u, by = v["broken-links"], v["unresolved"], v["bad-yaml"]
        ext_counters, ext_fail = "", 0
        for ln in lines(ext, "EXT "):
            m = re.match(r"^EXT (\S+) fail=(\d+) warn=\d+(.*)$", ln)
            if not m:
                continue
            ext_fail += int(m.group(2))
            for tok in m.group(3).split(" "):
                mm = re.match(r"^([A-Za-z0-9_.-]*)=(\d*)$", tok)
                if mm:
                    ext_counters += f"  {mm.group(1)}:{mm.group(2)}"
        parts = [f"{r[0]}:{v[r[0]] or ('-' if r[0] == 'missed-links-added' else '?')}"
                 for r in RULES if r[5] != "scheduled"]
        summary = "  ".join(parts) + ext_counters
        say(f"{C}== summary =={Z}  {summary}")
    finally:
        if gate_only:
            sys.stdout.close()
            sys.stdout = stdout

    if not gate_only and not baseline:   # --baseline writes config, it is not a lint run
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
    leaks = secret_additions(kb)
    if leaks:
        print("\n".join(f"  SECRET-ADDED {rule} {path}:{n}" for rule, path, n in leaks))
        fail("this change adds key material (rule and place named above; the text is not shown)")
    ignored = ignored_pages(kb, cfg)
    if ignored:
        print("\n".join(f"  IGNORED-PAGE {p}" for p in ignored))
        fail("wiki pages in content_dirs are gitignored, so they are never committed or linted")
    try:
        blocks = wikilib.context_block_problems(kb)
    except Exception as e:  # noqa: BLE001  (fail closed, never pass blind)
        blocks = []
        print(f"  CONTEXT-BLOCKS check could not run ({type(e).__name__}: {e})")
        fail("the context_blocks check could not run; failing closed", 2)
    if blocks:
        print("\n".join(f"  CONTEXT-BLOCKS {p}" for p in blocks))
        fail("context_blocks in wiki.config.json does not give every session-context provider "
             "a ceiling within the cap (each problem named above)")
    if baseline:
        return write_baseline(kb, v, left)
    # A counter that could not be read (its checker crashed or printed no count) must fail
    # closed like the hard checks, never pass blind.
    unread = [r[0] for r in ERRORS if not v[r[0]].isdigit()]
    if unread:
        fail(f"counters could not be read: {', '.join(unread)}; their checker failed "
             f"-- failing closed; run lint on its own to see why", 2)
    over = [(r[0], v[r[0]]) for r in ERRORS if v[r[0]].isdigit() and int(v[r[0]]) > 0]
    if over:
        # One line per rule that refuses, so the gate log and a reader can name it. Gate-only
        # output printed no finding lines above, so name the pages here.
        print("\n".join(f"  ERROR {n}={val}" for n, val in over))
        if gate_only:
            for n, _ in over:
                say(left[n])
        fail("errors: " + ", ".join(n for n, _ in over))
    if skip_bad or unused:
        print("\n".join([f"  SKIP-INVALID {why}" for why in skip_bad]
                        + [f"  SKIP-UNUSED {rule} {pg} (the page no longer fails this rule; "
                           f"remove it from lint_skip in wiki.config.json)" for rule, pg in unused]))
        fail("lint_skip in wiki.config.json names a rule or a page it cannot skip")
    bad_entry = lines(core, "  CONFIG entry_pages ")
    if bad_entry or field(core, "CORE ", "entrycfg") not in ("", "0"):
        print("\n".join(bad_entry))
        fail("entry_pages in wiki.config.json names no tracked page to start the island check from")
    if isinstance(seen_cfg.get("advisory_budgets"), dict) and seen_cfg["advisory_budgets"]:
        print("  CONFIG advisory_budgets is no longer read: every error rule refuses. Remove it "
              "from wiki.config.json (`lint.py --baseline` removes it and lists in lint_skip the "
              "pages that fail today)")
        fail("wiki.config.json still sets advisory_budgets")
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
    print(f"{G}OK{Z} (no errors)")
    return 0


def scheduled_report(kb, core, core_rc, core_err, since):
    """The scheduled rules' findings and one SCHEDULED count line, for a daily job. Exit 0 on a
    completed scan (whatever it found), 2 when a checker could not run."""
    if core_rc != 0:
        sys.stderr.write(core_err)
        return 2
    # A scan that could not see the repository or the range would count nothing and look clean.
    def git_ok(*args):
        return subprocess.run(["git", "-C", kb, *args], capture_output=True).returncode == 0
    if not git_ok("rev-parse", "--git-dir"):
        print(f"lint: --scheduled needs a git repository: {kb}", file=sys.stderr)
        return 2
    if since:
        # One commit ID from here on: a tag or a name that is also a path means the same commit.
        r = subprocess.run(["git", "-C", kb, "rev-parse", "--verify", "-q", f"{since}^{{commit}}"],
                           capture_output=True, text=True)
        if since.startswith("-") or r.returncode != 0 or not r.stdout.strip():
            print(f"lint: --since {since} is not a revision in {kb}", file=sys.stderr)
            return 2
        since = r.stdout.strip()
    extra = ("--range", f"{since}..HEAD") if since else ()
    neigh = run("neighbor-scope.py", "--all", *extra, kb)[0]   # a job reads every line
    vendor = run("vendor-check.py", kb)[0]
    src = {"core": core, "neigh": neigh, "vendor": vendor}
    counts = []
    for name, where, how, _, prefix, _, _ in SCHEDULED:
        found = lines(src[where], prefix)
        if name == "neighbors":
            # A linker that only points at the changed page has nothing to reconcile. The job
            # gets the ones that repeat a value the change touched.
            found = [ln for ln in found if "(MENTIONS)" not in ln]
        if found:
            print("\n".join(found))
        n = value(src[where], how)
        if name in ("vendor", "neighbors") and n:   # vendor prints no single number; neighbors
            n = str(len(found))                     # counts only the lines kept above
        if not n.isdigit():
            print(f"lint: could not read {name} (its checker failed)", file=sys.stderr)
            return 2
        counts.append(f"{name}={n}")
    try:
        cuts, starts = context_cuts(kb, since)
    except (OSError, ValueError) as e:
        print(f"lint: context events could not be read: {e}", file=sys.stderr)
        return 2
    if cuts:
        print("\n".join(cuts))
    counts += [f"context-cuts={len(cuts)}", f"context-starts={starts}"]
    print("SCHEDULED " + " ".join(counts))
    return 0


def context_cuts(kb, since):
    """([CONTEXT-CUT line], sessions started) from the session-start events recorded after
    --since's commit time (else the last 24 hours): one line per block and state, with its
    largest size, ceiling, count, last time and repositories. Only a wiki that sets
    context_blocks reports them; one that opted out keeps its old rows unreported."""
    if wikilib.context_ceilings(wikilib.load_config(kb))[0] is None:
        return [], 0
    if since:   # a commit ID, resolved by the caller
        r = subprocess.run(["git", "-C", kb, "show", "-s", "--format=%ct", since],
                           capture_output=True, text=True)
        t = datetime.fromtimestamp(int(r.stdout.strip()), timezone.utc)
    else:
        t = datetime.now(timezone.utc) - timedelta(days=1)
    events = wikilib.read_context_events(kb, t.strftime("%Y-%m-%dT%H:%M:%SZ"))
    starts = sum(1 for e in events if e["id"] == "start")
    groups = {}
    for e in events:
        if e["id"] != "start":
            groups.setdefault((e["id"], e["state"]), []).append(e)
    out = []
    for (pid, state), evs in sorted(groups.items()):
        raw = max(e["raw"] for e in evs)
        repos = ", ".join(sorted({e["repo"] for e in evs if e["repo"]})) or "none"
        out.append(f"  CONTEXT-CUT {pid} {state} {raw} of {evs[-1]['ceiling']} chars, "
                   f"{len(evs)} time(s), last {evs[-1]['time']} (repo {repos})")
    return out, starts


def write_baseline(kb, values, left):
    """For a wiki turning the gate on with a backlog: list in lint_skip every page that fails an
    error rule today, so commits can go on and each page still has to be fixed to leave the list.
    Rules that judge only the current change get no entries. Removes advisory_budgets, which is
    no longer read. Refuses (exit 2), writing nothing, when the config does not parse or a
    counter could not be read: a guess would erase settings or record a wrong list."""
    path = os.path.join(kb, "wiki.config.json")
    cfg = {}
    if os.path.exists(path):
        try:
            with open(path, encoding="utf-8") as fh:
                cfg = json.load(fh)
        except (OSError, ValueError) as e:
            print(f"lint: --baseline cannot read {path} ({e}); nothing written", file=sys.stderr)
            return 2
        if not isinstance(cfg, dict):
            print(f"lint: --baseline: {path} is not a JSON object; nothing written",
                  file=sys.stderr)
            return 2
    unread = [r[0] for r in ERRORS if not values.get(r[0], "").isdigit()]
    if unread:
        print(f"lint: --baseline could not read {', '.join(unread)} (their checker failed); "
              f"nothing written", file=sys.stderr)
        return 2
    prefix = {r[0]: r[4] for r in ERRORS}
    new = {}
    for rule in SKIPPABLE:
        pages = sorted({finding_page(ln, prefix[rule]) for ln in left[rule]} - {""})
        if pages:
            new[rule] = pages
    cfg.pop("advisory_budgets", None)
    cfg.pop("lint_skip", None)
    if new:
        cfg["lint_skip"] = new
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(cfg, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    os.replace(tmp, path)
    print("BASELINE " + " ".join(f"{rule}={len(new.get(rule, []))}" for rule in SKIPPABLE))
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


def secret_additions(kb):
    """Key material on lines this change ADDS: what the index stages at the commit gate, else the
    working tree's change against HEAD. Lines already committed are never re-judged, so adding
    the rule never fails an existing wiki on an unrelated commit."""
    def git(*args):
        r = subprocess.run(["git", "-c", "core.quotepath=false", *args], cwd=kb,
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        return r.returncode, r.stdout
    if git("rev-parse", "--git-dir")[0] != 0:
        return []
    base = ["diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames", "--diff-filter=AM"]
    has_head = git("rev-parse", "--verify", "-q", "HEAD")[0] == 0
    if os.environ.get("WIKI_CHECK_INDEX") == "1":
        args = base + ["--cached"] + (["HEAD"] if has_head else [])
    else:
        args = base + (["HEAD"] if has_head else ["--cached"])
    import secretscreen
    return secretscreen.diff_findings(git(*args)[1])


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
