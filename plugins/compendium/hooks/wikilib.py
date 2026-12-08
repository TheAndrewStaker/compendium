#!/usr/bin/env python3
"""Shared helpers for the wiki hooks: root resolution, config load, git file listing,
frontmatter parsing. Every hook imports this so per-wiki settings live in one place
(wiki.config.json at the wiki root) instead of being hardcoded in each script.

Root resolution order:
  1. explicit argv path (a script's optional [WIKI_ROOT] argument)
  2. $CLAUDE_PLUGIN_OPTION_WIKI_ROOT  (set by the plugin's userConfig)
  3. $WIKI_ROOT                       (plain env override, e.g. for tests)
  4. ~/wiki                           (default)

Extensions may use only the names in STABLE_API (a test enforces it); everything else here is
core's internal surface and can change in any release.
"""
import datetime
import functools
import json
import os
import re
import urllib.parse
import subprocess
import sys
import time


def _utf8_stdio():
    """Pin UTF-8 (and LF on output) on the standard streams. On Windows they default to the
    legacy code page (cp1252), so printing a non-ASCII character such as an arrow raises
    UnicodeEncodeError whenever a script is started as plain `python3 script.py` rather than
    through hooks/wiki-python.sh. On a UTF-8 POSIX host this changes nothing."""
    for name, kw in (("stdin", {}), ("stdout", {"newline": "\n"}),
                     ("stderr", {"newline": "\n", "errors": "backslashreplace"})):
        stream = getattr(sys, name, None)
        try:
            stream.reconfigure(encoding="utf-8", **kw)
        except Exception:  # None, not a TextIOWrapper, or already read from
            pass


_utf8_stdio()


def _git_env_config():
    """Settings for every git this process starts (GIT_CONFIG_COUNT, git 2.31+; older git
    ignores it), so no call site can forget them:
      core.safecrlf=false   on core.autocrlf hosts (Git for Windows' default) git prints "LF
                            will be replaced by CRLF" on stderr for each touched file, and from
                            a hook that noise reaches the agent. Conversion itself is unchanged.
      core.quotePath=false  git otherwise prints a non-ASCII path quoted ("caf\\303\\251.md"),
                            which no page test matches, so every check skipped such pages."""
    env = os.environ
    try:
        n = int(env.get("GIT_CONFIG_COUNT") or 0)
    except ValueError:
        return
    have = {env.get(f"GIT_CONFIG_KEY_{i}") for i in range(n)}
    for key, value in (("core.safecrlf", "false"), ("core.quotePath", "false")):
        if key not in have:
            env[f"GIT_CONFIG_KEY_{n}"] = key
            env[f"GIT_CONFIG_VALUE_{n}"] = value
            n += 1
    env["GIT_CONFIG_COUNT"] = str(n)


_git_env_config()

# Defaults are the out-of-the-box wiki shape. wiki.config.json overrides any key.
DEFAULTS = {
    # content page-type dirs (Karpathy page types). An extension's setup adds its own dirs
    # to the wiki's wiki.config.json; core never lists them.
    "content_dirs": [
        "entities/", "concepts/", "notes/", "analyses/", "decisions/", "reference/",
    ],
    # dirs whose pages hold prose that can mention other pages (missed-link scan)
    "prose_dirs": [
        "entities/", "concepts/", "notes/", "decisions/", "analyses/", "reference/",
    ],
    # dirs that define canonical entity/concept pages (missed-link term source)
    "entity_dirs": ["entities/", "concepts/"],
    # top-level landmark singletons: exempt from type: and orphan checks
    "landmark_files": ["AGENTS.md", "CLAUDE.md", "STATE.md", "KNOWLEDGE.md", "ROADMAP.md", "README.md"],
    # the entry map: wiki-root-relative pages a reader starts from. A page that has incoming
    # links but no path to it from these, following links forward, is an ISLAND. When the
    # default page is absent and the wiki does not set this key, islands fall back to the
    # undirected check (outside the largest linked cluster); a page named here explicitly
    # that is not tracked refuses the lint (CONFIG).
    "entry_pages": ["KNOWLEDGE.md"],
    # extra basenames the user wants orphan-exempt (e.g. a people roster)
    "orphan_exempt_extra": [],
    # path prefixes exempt from the orphan check (parallel to the hardcoded archive/sources/
    # commands/ prefixes): a dated-log directory nothing links TO by design, e.g. "journal/"
    "orphan_exempt_dirs": [],
    # path prefixes exempt from the stale-timestamp check: a dated-log directory whose files
    # are expected to age past stale_days by design, e.g. "journal/"
    "stale_exempt_dirs": [],
    # page types exempt from the calendar part of the stale check: dated records, which say what
    # was true when written (a decision, an analysis, a source summary). A page's own OKF
    # `stale_after` still applies. [] restores the plain calendar rule for every type.
    "stale_exempt_types": ["decision-log", "decision", "analysis", "notes", "note", "archive"],
    "wanted_exempt_dirs": [],
    # extra basenames exempt from the type: frontmatter requirement
    "type_exempt_extra": [],
    # path prefixes that are not wiki pages: the raw layer, plus agent tooling that sits
    # beside the wiki when its root is also the agent config dir. Excluded from the graph
    # and from search so tooling never outranks knowledge. Memory dirs drop out too via
    # is_memory() -- a separate store with its own index.
    # (.wiki/, the vendored extension payloads, is always excluded on top of this list.)
    "corpus_exclude": ["sources/", "commands/", "skills/", "hooks/"],
    # lowercased terms too generic to require a canonical link to (missed-link stoplist)
    "missed_link_stop": [],
    "missed_link_short": [],
    # lowercased titles/aliases allowed on more than one page (collision advisory exemptions)
    "collision_exempt": [],
    # per-type required frontmatter fields (advisory MISSING-FIELD; Wikidata-style hints).
    # Keys are type: values; values are lists of frontmatter keys that type should carry.
    # prose words at which a content page is reported OVERSIZE (tables and code excluded); 0 = off
    "page_max_words": 8000,
    "type_requirements": {
        "notes": ["sources"],
        "entity": ["description"],
        "external-pointer": ["resource", "remote_path", "audience"],
    },
    # description length at which the retrieval line has stopped being a scannable line.
    # An outlier guard, deliberately above the natural spread: a description is indexed at
    # 2x weight, so trimming one to fit a threshold deletes ranked terms.
    "desc_max_chars": 400,
    # advisory "consider re-confirming" age: days since verified[].at, else generated.at
    "stale_days": 120,
    # a wiki with fewer than this many content pages is "young" (capture, don't query)
    "young_wiki_pages": 20,
    # chars of hook context (SessionStart and SubagentStart additionalContext, systemMessage).
    # Claude Code replaces a hook string over 10000 chars with its first 2000 and a file path,
    # so values above 10000 are clamped to it. Over the cap, whole blocks are dropped from the
    # lowest priority up (session-status.py --measure lists them).
    "context_max_chars": 9000,
    # timestamp-drift advisory: flag a page whose last real git edit is more than this
    # many days newer than its declared verified/generated date. 0 disables the check.
    "timestamp_drift_days": 0,
    # commit subjects matching this (case-insensitive) regex are ignored when computing
    # a page's last-edit date for the drift check (routine autosave commits aren't edits).
    "drift_exempt_commit_pattern": "session auto-save",
    # maintenance nudge: warn at session start if analyses/reflection-*.md is older than this
    # many days (or never run). 0 disables the check.
    "reflect_nudge_days": 0,
    # maintenance nudge by change: warn at session start once this many content pages changed
    # since the newest reflection log (or ever, if reflect has never run). 0 disables it.
    "reflect_nudge_pages": 20,
    # search rank multiplier applied to superseded/archived pages' BM25 score.
    # 1.0 disables the down-rank; 0.0 would drop them from ranked results entirely.
    "superseded_downrank": 0.4,
    # lifecycle mutations are explicit and independently configurable
    "auto_commit": True,
    "auto_push": False,
    "topology": "hub-and-spokes",
    # A file bigger than this (MB) is never committed: lint refuses it (LARGE-FILE) and
    # stage-source sends it to the gitignored sources-media/ instead of sources/. GitHub warns at
    # 50 MiB and refuses 100 MiB, and a big file stays in history after deletion. 0 disables.
    "large_file_mb": 25,
    # where meeting-notes looks for a new transcript when the user gives no path
    "source_inbox": "~/Downloads",
    # pages an error rule passes over, by rule name: {"oversize": ["analyses/long.md"]}. For a
    # backlog found when the gate is first turned on (lint.py --baseline writes it); an entry
    # whose page no longer fails the rule is refused.
    "lint_skip": {},
    # wiki-resident extensions to run (<wiki>/.wiki/ext/<name>/), see hooks/ext.py
    "extensions": [],
    # former built-ins the owner dropped on purpose (wiki-vendor --force-core-only records it)
    "extensions_declined": [],
}

# The names an extension may use (`wikilib.X` in an add-on tree; a test enforces it). Adding a
# name is cheap; removing or changing the behavior of one is a breaking change for extensions
# and needs an ext.py API_SUPPORTED step.
STABLE_API = (
    "resolve_root", "load_config", "git_files", "corpus_files", "read", "git_text", "fm_block",
    "frontmatter_value", "frontmatter_values", "fm_list", "present", "renamed_from",
    "previous_frontmatter", "state_dir", "bash_writes", "changed_on", "verified_on",
    "event_line", "now_instant", "okf_actor", "trust_of",
)


# wiki-migrate's own commits: they rename frontmatter keys on every page and change no claim, so
# checks that judge "the last commit" or "the last real edit" must not count them.
MIGRATE_COMMIT_RE = re.compile(r"^Migrate: (refresh the vendored engine|frontmatter to OKF)")


def head_is_migration(kb):
    """True when HEAD is one of wiki-migrate's commits (see MIGRATE_COMMIT_RE)."""
    r = subprocess.run(["git", "log", "-1", "--format=%s"], cwd=kb, capture_output=True,
                       text=True, encoding="utf-8", errors="replace")
    return bool(MIGRATE_COMMIT_RE.search(r.stdout.strip()))


def own_wiki():
    """The wiki this copy is vendored into, if any: <wiki>/{bin,hooks}/<this file>."""
    own = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if os.path.isfile(os.path.join(own, "wiki.config.json")) or os.path.isfile(os.path.join(own, "KNOWLEDGE.md")):
        return own
    return None


def resolve_root(argv_root=None):
    if argv_root:
        return os.path.expanduser(argv_root)
    if own_wiki():
        return own_wiki()
    env = os.environ.get("CLAUDE_PLUGIN_OPTION_WIKI_ROOT") or os.environ.get("WIKI_ROOT")
    if env:
        return os.path.expanduser(env)
    return os.path.expanduser("~/wiki")


# Per-process memo of reads that do not change during one read-only run (lint.py runs a dozen
# checkers in one interpreter, each re-reading the same config, file list and pages). Off by
# default: a script that writes and then re-reads must see its own write. Only a caller that
# writes nothing turns it on, with enable_cache().
_CACHE = None


def enable_cache():
    global _CACHE
    _CACHE = {}


def run_inprocess(script, *args, stdin=""):
    """Run a standalone script in this interpreter: (stdout, stderr, exit code). On Windows an
    interpreter start costs ~150 ms, so an engine that runs a dozen scripts (lint.py,
    session-status.py) runs them here. A crash is exit 1 with its traceback on stderr, as a
    separate process would report it; argv, stdin, cwd and sys.path are restored after."""
    import contextlib
    import io
    import runpy
    import traceback
    out, err = io.StringIO(), io.StringIO()
    argv, cwd, path, sin = sys.argv, os.getcwd(), list(sys.path), sys.stdin
    rc = 0
    try:
        sys.argv = [script, *args]
        sys.stdin = io.StringIO(stdin)
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                runpy.run_path(script, run_name="__main__")
            except SystemExit as e:
                if isinstance(e.code, int):
                    rc = e.code
                elif e.code is not None:
                    print(e.code, file=sys.stderr)
                    rc = 1
            except Exception:  # noqa: BLE001
                traceback.print_exc()
                rc = 1
    finally:
        sys.argv, sys.stdin = argv, sin
        os.chdir(cwd)       # several scripts chdir into the wiki
        sys.path[:] = path
    return out.getvalue().rstrip("\n"), err.getvalue(), rc


def _memo(key, make):
    if _CACHE is None:
        return make()
    if key not in _CACHE:
        _CACHE[key] = make()
    return _CACHE[key]


def load_config(kb):
    if _CACHE is not None:
        return json.loads(_memo(("cfg", os.path.abspath(kb)),
                                lambda: json.dumps(_load_config(kb))))   # a fresh copy each call
    return _load_config(kb)


def _load_config(kb):
    """Defaults overlaid with wiki.config.json. At the commit gate (WIKI_CHECK_INDEX=1) the
    staged config is read, so an uncommitted edit cannot change the rules a commit is judged by."""
    cfg = dict(DEFAULTS)
    cfg.update(_user_config(kb, report=True))
    return cfg


def config_sets(kb, key):
    """True when the wiki's own wiki.config.json (the same snapshot load_config reads) sets
    `key`, as opposed to inheriting its default."""
    return key in _user_config(kb)


def _user_config(kb, report=False):
    """The keys wiki.config.json itself sets ({} when it is absent or unreadable)."""
    path = os.path.join(kb, "wiki.config.json")
    try:
        staged = None
        if os.environ.get("WIKI_CHECK_INDEX") == "1":
            r = subprocess.run(["git", "show", ":wiki.config.json"], cwd=kb, capture_output=True)
            if r.returncode == 0:
                staged = r.stdout.decode("utf-8")
        if staged is not None:
            user = json.loads(staged)
        else:
            with open(path, encoding="utf-8") as fh:
                user = json.load(fh)
        return user if isinstance(user, dict) else {}
    except FileNotFoundError:
        pass
    except (ValueError, OSError, UnicodeDecodeError) as exc:
        if report:
            print(f"# wiki.config.json ignored ({exc})", file=sys.stderr)
    return {}


def git_files(kb, pattern="*.md"):
    def make():
        # core.quotePath=false: by default git prints a non-ASCII path as "caf\303\251.md",
        # quoted, so such a page matched no *.md test and every check skipped it.
        out = subprocess.run(["git", "-c", "core.quotePath=false", "ls-files", pattern], cwd=kb,
                             capture_output=True, text=True, encoding="utf-8",
                             errors="replace").stdout
        return tuple(f for f in out.splitlines() if f)
    return list(_memo(("ls", os.path.abspath(kb), pattern, os.environ.get("GIT_INDEX_FILE")),
                      make))


def changed_paths(kb):
    """Paths this change adds or modifies: what the index stages against HEAD (all tracked files
    before the first commit). At the commit gate (WIKI_CHECK_INDEX=1) that is exactly the commit;
    a manual lint also counts unstaged edits and untracked files git would pick up. Gates that
    judge a change, not the wiki, read this, so legacy content never blocks an unrelated commit."""
    def make():
        def git(*args):
            r = subprocess.run(["git", *args], cwd=kb, capture_output=True, text=True,
                               encoding="utf-8", errors="replace")
            return r.returncode, r.stdout
        if git("rev-parse", "--git-dir")[0] != 0:
            return frozenset()
        if git("rev-parse", "--verify", "-q", "HEAD")[0] == 0:
            names = git("diff", "--cached", "--name-only", "-z", "--diff-filter=AM",
                        "--no-renames", "HEAD")[1]
            if os.environ.get("WIKI_CHECK_INDEX") != "1":
                names += git("diff", "--name-only", "-z", "--diff-filter=AM", "--no-renames")[1]
        else:
            names = git("ls-files", "-z")[1]
        if os.environ.get("WIKI_CHECK_INDEX") != "1":
            names += git("ls-files", "-z", "--others", "--exclude-standard")[1]
        return frozenset(f for f in names.split("\0") if f)
    return _memo(("changed", os.path.abspath(kb), os.environ.get("GIT_INDEX_FILE"),
                  os.environ.get("WIKI_CHECK_INDEX")), make)


def corpus_files(kb, cfg=None, pattern="*.md"):
    """Git-tracked pages that are actual wiki knowledge.

    The one definition of "the corpus", shared by the graph check and by search, so those
    two never disagree about what counts as a page. Drops corpus_exclude prefixes and the
    memory store.
    """
    cfg = cfg if cfg is not None else load_config(kb)
    skip = tuple(cfg.get("corpus_exclude") or ()) + (".wiki/",)
    return [f for f in git_files(kb, pattern)
            if not (skip and f.startswith(skip)) and not is_memory(f)]


_INDEX_TEXTS = None


def index_texts(kb):
    """{rel: text} for every tracked .md blob in the index (GIT_INDEX_FILE honoured), read
    in one cat-file batch. Cached per process."""
    global _INDEX_TEXTS
    if _INDEX_TEXTS is not None and _INDEX_TEXTS[0] == kb:
        return _INDEX_TEXTS[1]
    ls = subprocess.run(["git", "-c", "core.quotePath=false", "ls-files", "-s", "--", "*.md"], cwd=kb,
                        capture_output=True, text=True, encoding="utf-8", errors="replace").stdout
    shas = {}
    for line in ls.splitlines():
        meta, _, path = line.partition("\t")
        parts = meta.split()
        if len(parts) >= 2 and path:
            shas[path] = parts[1]
    texts = {}
    if shas:
        out = subprocess.run(["git", "cat-file", "--batch"], cwd=kb,
                             input=("\n".join(shas.values()) + "\n").encode(),
                             capture_output=True).stdout
        by_sha, pos = {}, 0
        while pos < len(out):
            nl = out.find(b"\n", pos)
            if nl < 0:
                break
            header = out[pos:nl].decode("utf-8", "replace").split()
            if len(header) < 3 or header[1] != "blob":
                pos = nl + 1
                continue
            size = int(header[2])
            by_sha[header[0]] = out[nl + 1:nl + 1 + size].decode("utf-8", "replace").replace("\r\n", "\n")
            pos = nl + 1 + size + 1
        texts = {p: by_sha[s] for p, s in shas.items() if s in by_sha}
    _INDEX_TEXTS = (kb, texts)
    return texts


def read(kb, rel):
    """A page's text. With WIKI_CHECK_INDEX=1 (the commit gate) a tracked page is read from
    the index being committed, so another session's uncommitted edits never decide this
    commit's verdict; anything not in the index falls back to the working tree."""
    if os.environ.get("WIKI_CHECK_INDEX") == "1":
        texts = index_texts(kb)
        if rel in texts:
            return texts[rel]

    def make():
        try:
            with open(os.path.join(kb, rel), encoding="utf-8", errors="replace") as fh:
                return fh.read()
        except OSError:
            return ""
    return _memo(("read", os.path.abspath(os.path.join(kb, rel))), make)


# Page types the engine's own commands write (`wiki pointer`). A wiki's `types` list never has
# to name them, and a pointer, whose job is to link out, is never a dead end.
ENGINE_TYPES = ("external-pointer",)


def link_dest(inner):
    """The file a markdown link's parentheses point at: the destination without its title or
    #anchor, with the <angle bracket> form and %20-style escapes CommonMark uses for a path
    that holds a space. "" when there is no destination ([x](  ))."""
    inner = inner.strip()
    if inner.startswith("<"):
        end = inner.find(">")
        t = inner[1:end] if end > 0 else ""
    else:
        t = (inner.split() or [""])[0]
    t = t.split("#")[0]
    return urllib.parse.unquote(t) if "%" in t else t


def fm_block(text):
    """The bare frontmatter block of a page, or "" when it has none."""
    m = re.match(r"^---\n(.*?)\n---", text, re.S)
    return m.group(1) if m else ""


def git_text(kb, rel, ref="HEAD"):
    """Content of `rel` at `ref` (ref "" reads the index), or "" when absent there."""
    # utf-8 explicitly: text=True alone decodes with the locale's codepage (cp1252 on Windows
    # outside wiki-python.sh's UTF-8 mode), which makes an unchanged non-ASCII body read as changed.
    r = subprocess.run(["git", "show", f"{ref}:{rel}"], cwd=kb, capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    return r.stdout.replace("\r\n", "\n") if r.returncode == 0 else ""


def renamed_from(kb, index=False):
    """{new_path: old_path} for renames against HEAD, staged (index=True) or in the tree."""
    args = ["git", "diff"] + (["--cached"] if index else []) + ["-M", "--name-status", "HEAD"]
    r = subprocess.run(args, cwd=kb, capture_output=True, text=True)
    out = {}
    for line in r.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) == 3 and parts[0].startswith("R"):
            out[parts[2]] = parts[1]
    return out


def previous_frontmatter(kb, rel, index=False, renames=None):
    """Frontmatter of `rel` as HEAD has it, following a staged rename; "" when the page is
    new. Lets a gate judge what changed rather than a state."""
    old = (renames or {}).get(rel, rel)
    return fm_block(git_text(kb, old))


NULLISH = {"~", "null", "Null", "NULL", "''", '""'}


def present(fm, key):
    """A field's value, with YAML nulls and empty quotes read as absent."""
    v = frontmatter_value(fm, key)
    return None if v is None or v.strip() in NULLISH else v


def state_dir(kb):
    """Machine-local state beside the lint history: <git-dir>/compendium, else <wiki>/.compendium."""
    r = subprocess.run(["git", "rev-parse", "--absolute-git-dir"], cwd=kb,
                       capture_output=True, text=True)
    gd = r.stdout.strip() if r.returncode == 0 else ""
    return os.path.join(gd, "compendium") if gd else os.path.join(kb, ".compendium")


def strip_yaml_comment(line):
    """A YAML line without its trailing comment: a `#` after whitespace, outside quotes."""
    quote = None
    for i, ch in enumerate(line):
        if quote:
            if ch == quote:
                quote = None
        elif ch in "\"'":
            quote = ch
        elif ch == "#" and (i == 0 or line[i - 1] in " \t"):
            return line[:i].rstrip()
    return line


def frontmatter_value(text, key):
    # [ \t]* not \s*: \s crosses the newline, so a key with a block list below it returns
    # that list's first item (marker attached), and an empty key returns the NEXT key's value.
    # A whole page is narrowed to its frontmatter block; a bare block is read in full, so a
    # key past any fixed offset (e.g. below a long flow list) is still found.
    block = re.match(r"^---\n(.*?)\n---", text, re.S)
    scope = block.group(1) if block else text
    m = re.search(r"^" + re.escape(key) + r":[ \t]*(.+)$", scope, re.M)
    return m.group(1).strip() if m else None


_WRITE_MARKERS = re.compile(
    r"(\bsed\s+-i|\bperl\s+-[a-z]*i|\btee\b|open\([^)]*['\"][wa]|write_text|\.write\(|"
    r"\bwiki-fm['\"]?\s+set\b|\bmv\s|\bcp\s)")


def bash_writes(cmd, rel):
    """True when a shell command names `rel` and visibly writes it: as a redirect target,
    or alongside an in-place edit, a file opened for writing, or wiki-fm set."""
    if rel not in cmd:
        return False
    if re.search(r">>?\s*['\"]?[^\s'\"]*" + re.escape(rel), cmd):
        return True
    return bool(_WRITE_MARKERS.search(cmd))


def fm_list(fm_text, key):
    """Every value under `key` — inline flow ([a, b]), single scalar, or block list.

    Use for any key that may carry more than one value. Reading such a key with
    frontmatter_value sees at most the first entry, which silently narrows whatever
    the caller does with it.
    """
    m = re.search(r"^" + re.escape(key) + r":[ \t]*(.*)$", fm_text, re.M)
    if not m:
        return []
    val = m.group(1).strip()
    if val.startswith("["):
        return [a.strip().strip("'\"") for a in val.strip("[]").split(",") if a.strip()]
    if val:
        return [val.strip("'\"")]
    out = []
    for line in fm_text[m.end():].lstrip("\n").split("\n"):
        item = re.match(r"^\s*-\s+(.+)$", line)
        if not item:
            break
        out.append(item.group(1).strip().strip("'\""))
    return out


_FOLDED = (">", ">-", ">+", "|", "|-", "|+")


def _split_flow(body):
    """Split a flow list's body on commas outside quotes."""
    items, cur, quote = [], "", None
    for ch in body:
        if quote:
            cur += ch
            if ch == quote:
                quote = None
        elif ch in "'\"":
            quote, cur = ch, cur + ch
        elif ch == ",":
            items.append(cur)
            cur = ""
        else:
            cur += ch
    items.append(cur)
    return [i.strip().strip("'\"").strip() for i in items if i.strip().strip("'\"").strip()]


def _is_locator(entry):
    return citation_kind(entry) != "freetext"


def _split_scalar(text):
    """A scalar citation: comma-separated locators split apart, prose kept whole. Adjacent
    non-locator pieces are rejoined, so a comma inside prose never fragments it."""
    out = []
    for piece in (p.strip() for p in text.split(",")):
        if not piece:
            continue
        if out and not _is_locator(piece) and not _is_locator(out[-1]):
            out[-1] = out[-1] + ", " + piece
        else:
            out.append(piece)
    return out


def _flow_items(body):
    """Split a flow body on commas outside quotes and braces; items keep their quotes."""
    items, cur, quote, depth = [], "", None, 0
    for ch in body:
        if quote:
            cur += ch
            if ch == quote:
                quote = None
            continue
        if ch in "'\"":
            quote = ch
        elif ch in "{[":
            depth += 1
        elif ch in "}]":
            depth -= 1
        elif ch == "," and depth == 0:
            items.append(cur.strip())
            cur = ""
            continue
        cur += ch
    if cur.strip():
        items.append(cur.strip())
    return items


def _unquote(v):
    """A YAML scalar's value: a double-quoted one unescaped (its `\\\\` is one backslash, as in a
    Windows path the migration writes), a single-quoted one with `''` as one quote."""
    v = strip_yaml_comment(v).strip()
    if len(v) >= 2 and v[0] == v[-1] == '"':
        try:
            return json.loads(v)
        except ValueError:
            return v[1:-1]
    if len(v) >= 2 and v[0] == v[-1] == "'":
        return v[1:-1].replace("''", "'")
    return v


def _flow_mapping(text):
    """`{a: x, b: 'y'}` (braces optional) as a dict of strings."""
    text = text.strip()
    if text.startswith("{") and text.endswith("}"):
        text = text[1:-1]
    out = {}
    for item in _flow_items(text):
        k, sep, v = item.partition(":")
        if sep:
            out[k.strip()] = _unquote(v)
    return out


def okf_entries(fm_text, key):
    """The mappings under an OKF mapping-valued key (`sources`, `generated`, `verified`), as a
    list of dicts: a flow mapping `{by: x, at: y}`, a flow list of them, a block mapping, or a
    block list whose items are `- k: v` (with indented continuation keys) or `- {k: v}`. A bare
    scalar item (`- path`) is read as {"resource": path}, so a hand-written plain list still
    reads. Line-based, like every frontmatter reader here: no YAML dependency."""
    m = re.search(r"^" + re.escape(key) + r":[ \t]*(.*)$", fm_text, re.M)
    if not m:
        return []
    head = strip_yaml_comment(m.group(1)).strip()
    if head.startswith("{"):
        return [_flow_mapping(head)]
    if head.startswith("["):
        inner = head[1:-1] if head.endswith("]") else head[1:]
        return [_flow_mapping(i) if i.startswith("{") else {"resource": _unquote(i)}
                for i in _flow_items(inner)]
    if head:
        return [{"resource": _unquote(head)}]
    out, cur = [], None
    for line in fm_text[m.end():].lstrip("\n").split("\n"):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line.startswith((" ", "\t", "-")):
            break
        item = re.match(r"^\s*-\s+(.*)$", line)
        if item:
            body = item.group(1).strip()
            if body.startswith("{"):
                cur = _flow_mapping(body)
            elif re.match(r"^[A-Za-z_][\w-]*:(\s|$)", body):
                cur = _flow_mapping(body)
            else:
                cur = {"resource": _unquote(body)}
            out.append(cur)
            continue
        kv = re.match(r"^\s+([A-Za-z_][\w-]*):[ \t]*(.*)$", line)
        if kv:
            if cur is None:
                cur = {}
                out.append(cur)
            cur[kv.group(1)] = _unquote(kv.group(2))
            continue
        break
    return out


def _date(v):
    m = re.match(r"\s*['\"]?(\d{4}-\d{2}-\d{2})", v or "")
    return m.group(1) if m else ""


def changed_on(fm_text):
    """The last meaningful content change, as YYYY-MM-DD: OKF `generated.at`, else the legacy
    `timestamp:`. "" when the page has neither."""
    for e in okf_entries(fm_text, "generated"):
        if _date(e.get("at")):
            return _date(e.get("at"))
    return _date(frontmatter_value(fm_text, "timestamp"))


def verified_on(fm_text):
    """The latest re-verification, as YYYY-MM-DD: the newest OKF `verified[].at`, else the
    legacy `reviewed:`. "" when the page records none."""
    dates = [_date(e.get("at")) for e in okf_entries(fm_text, "verified")]
    dates = [d for d in dates if d]
    return max(dates) if dates else _date(frontmatter_value(fm_text, "reviewed"))


def _timed_instant(v):
    """An RFC 3339 date-time as an aware datetime, or None for a date-only or unreadable value."""
    m = re.match(r"\s*['\"]?(\d{4}-\d{2}-\d{2}T[^'\"\s]+)", v or "")
    if not m:
        return None
    t = m.group(1).replace("Z", "+00:00")
    try:
        d = datetime.datetime.fromisoformat(t)
    except ValueError:
        return None
    return d if d.tzinfo else None


def checked_instant(fm_text):
    """The moment a page was last known right, when its newest event (the later of `generated.at`
    and each `verified[].at`) records a time of day: an aware datetime. None when that event is
    date-only (a legacy `reviewed:`/`timestamp:`, or a bare date), so callers compare dates."""
    events = [e.get("at") for e in okf_entries(fm_text, "verified")]
    events += [e.get("at") for e in okf_entries(fm_text, "generated")[:1]]
    top = checked_on(fm_text)
    if not top:
        return None
    same = [v for v in events if _date(v) == top]
    if not same or any(_timed_instant(v) is None for v in same):
        return None
    return max(_timed_instant(v) for v in same)


def checked_on(fm_text):
    """The date a page was last known right: the later of its last change and its last
    verification (a verification older than a rewrite checked a version that no longer exists)."""
    return max(verified_on(fm_text), changed_on(fm_text))


def owes_review_date(text, rel, cfg):
    """Whether a page is evergreen: read as true now, so it carries a review deadline in OKF
    `stale_after`. Not a superseded or deprecated page (its successor carries the claim), not
    the raw layer or an exempt directory, not a root landmark or a folder index, and not a dated record (`stale_exempt_types`: a
    decision, an analysis or a note says what was true when written)."""
    fm = fm_block(text) or ""
    if not fm:
        return False
    status = (frontmatter_value(fm, "status") or "").strip().strip("'\"").lower()
    if supersede_marker(text) or status == "deprecated":
        return False
    skip = tuple((cfg.get("stale_exempt_dirs") or []) + (cfg.get("corpus_exclude") or []))
    if skip and rel.startswith(skip):
        return False
    # Content pages only: a root landmark (the map, a generated board) and a folder index are
    # navigation, kept current by the pages they list.
    dirs = tuple(cfg.get("content_dirs") or [])
    if not rel.startswith(dirs) or os.path.basename(rel) == "index.md":
        return False
    typ = (frontmatter_value(fm, "type") or "").strip().strip("'\"")
    return bool(typ) and typ not in (cfg.get("stale_exempt_types") or [])


def review_deadline(since, cfg):
    """The review deadline for a page last checked on `since` (YYYY-MM-DD; "" means today):
    that day plus `stale_days`, as an OKF date. The interval is the producer's policy; the
    page carries the resulting absolute date (OKF 5.5 has no relative form)."""
    try:
        day = datetime.date.fromisoformat((since or "")[:10])
    except ValueError:
        day = datetime.datetime.now(datetime.timezone.utc).date()
    return (day + datetime.timedelta(days=int(cfg.get("stale_days") or 120))).isoformat()


def stale_reason(text, rel, cfg, today=None):
    """Why a page is due a re-check, or "" when it is not. One rule for lint and reflect, and
    it is OKF's (5.5, 11.2): only `stale_after` decides. A superseded or `status: deprecated`
    page is never stale (its successor carries the claim); a value that does not parse is
    never fresh. A page with no `stale_after` declares no review date and is not stale; an
    evergreen page without one is reported separately (NO-REVIEW-DATE), and the tools write
    the date (`wiki-fm stamp`, `wiki-fm set verified=now`, `wiki lint --fix`)."""
    fm = fm_block(text) or ""
    status = (frontmatter_value(fm, "status") or "").strip().strip("'\"").lower()
    if supersede_marker(text) or status == "deprecated":
        return ""
    raw = (frontmatter_value(fm, "stale_after") or "").strip()
    if not raw:
        return ""
    sa = _instant(raw)
    if sa is None:
        return f"stale_after {raw!r} does not parse as a date"
    now = datetime.datetime.combine(today, datetime.time(), datetime.timezone.utc) if today \
        else datetime.datetime.now(datetime.timezone.utc)
    return f"stale_after {raw.strip(chr(39) + chr(34))} passed" if now >= sa else ""


OKF_STATUS = ("draft", "stable", "deprecated")


def _instant(v):
    """An OKF timestamp as an aware datetime (a bare date is its start of day UTC, §5), or None."""
    s = (v or "").strip().strip("'\"")
    if not s:
        return None
    try:
        d = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        return None
    return d if d.tzinfo else d.replace(tzinfo=datetime.timezone.utc)


def trust_of(text, now=None):
    """OKF v0.3 trust signals for one page (§7, §5): {"tier", "status", "stale", "generated",
    "verified"}. tier: human-reviewed when a current verification is by `human:`, else
    machine-confirmed when any is current, else unverified; a verification is current only if
    its `at` is not before generated.at (an older one checked a version that no longer exists).
    status: the OKF value, `deprecated` for a superseded page, an author value outside the enum
    reported as-is (consumers treat it as not stable). stale: stale_after has passed."""
    fm = fm_block(text) or ""
    gen = next((e for e in okf_entries(fm, "generated") if e.get("at")), None)
    gen_at = _instant(gen["at"]) if gen else _instant(frontmatter_value(fm, "timestamp"))
    events = [e for e in okf_entries(fm, "verified") if _instant(e.get("at"))]
    if not events and frontmatter_value(fm, "reviewed"):
        events = [{"by": DEFAULT_ACTOR, "at": frontmatter_value(fm, "reviewed")}]
    current = [e for e in events if gen_at is None or _instant(e["at"]) >= gen_at]
    tier = ("human-reviewed" if any(str(e.get("by", "")).startswith("human:") for e in current)
            else "machine-confirmed" if current else "unverified")
    raw = (frontmatter_value(fm, "status") or "").strip().strip("'\"")
    status = raw if raw in OKF_STATUS else ("deprecated" if supersede_marker(text)
                                            else (raw + " (not an OKF status)") if raw else "stable")
    sa_raw = (frontmatter_value(fm, "stale_after") or "").strip()
    sa = _instant(sa_raw)
    now = now or datetime.datetime.now(datetime.timezone.utc)
    newest = max((_instant(e["at"]) for e in current), default=None)
    # the newest verification that no longer counts: it checked a version since changed
    lapsed = max((_instant(e["at"]) for e in events if e not in current), default=None)
    # A stale_after that does not parse is never read as fresh (OKF §5.5, §11.2).
    return {"tier": tier, "status": status, "stale": bool((sa and now >= sa) or (sa_raw and not sa)),
            "generated": gen_at.date().isoformat() if gen_at else "",
            "verified": newest.date().isoformat() if newest else "",
            "lapsed": lapsed.date().isoformat() if lapsed and not newest else ""}


TIER_RANK = {"human-reviewed": 0, "machine-confirmed": 1, "unverified": 2}


def trust_order(t):
    """Sort key for pages that disagree, most trustworthy first (OKF v0.3 consumer guidance, as
    okf-consume applies it): a current status (`stable`, then `draft`) before anything else, then
    the trust tier, then not past `stale_after`, then the later `generated`."""
    status = {"stable": 0, "draft": 1}.get(t["status"], 2)
    return (status, TIER_RANK.get(t["tier"], 3), t["stale"],
            "".join(chr(0x10FFFF - ord(c)) for c in (t["generated"] or "")))


# Who OKF's `generated.by` / `verified[].by` name when compendium writes them (OKF v0.3 §7):
# an automated process, so a consumer reads the page as machine-confirmed, never human-reviewed.
# `okf.actor` in wiki.config.json overrides; a `human:` actor is only for what a person confirmed.
DEFAULT_ACTOR = "process:compendium"
# remote_url: an external-pointer's target, before it moved to OKF's own `resource` (section 4.1).
LEGACY_KEYS = {"timestamp": "generated", "reviewed": "verified", "synthesized_from": "sources",
               "remote_url": "resource"}


def now_instant():
    """Now as an OKF date-time (RFC 3339, UTC, seconds)."""
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def okf_actor(kb):
    okf = load_config(kb).get("okf") or {}
    return okf.get("actor") or DEFAULT_ACTOR


def event_line(key, by, at):
    """One `generated:`/`verified:` line in the single-line shape every reader here parses."""
    return f'{key}: {{by: "{by}", at: "{at}"}}'


def source_lines(entries):
    """A `sources:` block, one `- resource:` per entry (OKF v0.3 §5.1): a path, a URL, or a
    free-text scope descriptor a consumer cannot follow."""
    out = ["sources:"]
    for e in entries:
        out.append("  - resource: " + json.dumps(e, ensure_ascii=False))
    return out


def legacy_fields(fm_text):
    """The old keys a page still carries: OKF v0.1 timestamp; compendium's reviewed, synthesized_from."""
    return [k for k in LEGACY_KEYS if re.search(r"^" + k + r":", fm_text, re.M)]


def source_key(fm_text):
    """Which key carries the page's sources: OKF `sources`, else legacy `synthesized_from`."""
    if re.search(r"^sources:", fm_text, re.M):
        return "sources"
    return "synthesized_from" if re.search(r"^synthesized_from:", fm_text, re.M) else None


def fm_sources(fm_text, key=None):
    """Citations a page was written from. With no key: OKF `sources` (each entry's `resource`),
    else the legacy `synthesized_from`. An explicit key reads that key only."""
    if key is None:
        key = source_key(fm_text)
        if key is None:
            return []
    if key == "sources":
        return [e["resource"] for e in okf_entries(fm_text, "sources") if e.get("resource")]
    return _legacy_sources(fm_text, key)


def _legacy_sources(fm_text, key):
    """Citations under `key`: block list, flow list (quote-aware), folded or literal block
    scalar, or plain scalar. Scalars split on commas between locators (paths, URLs)."""
    m = re.search(r"^" + re.escape(key) + r":[ \t]*(.*)$", fm_text, re.M)
    if not m:
        return []
    head = re.sub(r"\s+#.*$", "", m.group(1)).strip() if not m.group(1).strip()[:1] in "'\"" else m.group(1).strip()
    rest = fm_text[m.end():].lstrip("\n").split("\n")
    if head in _FOLDED:
        body = []
        for line in rest:
            if line.strip() and not line.startswith((" ", "\t")):
                break
            if line.strip():
                body.append(line.strip())
        return _split_scalar(" ".join(body))
    if head.startswith("["):
        return _split_flow(head.strip()[1:-1] if head.endswith("]") else head[1:])
    if head:
        return _split_scalar(head.strip("'\""))
    out = []
    for line in rest:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        item = re.match(r"^\s*-\s+(.+)$", line)
        if not item:
            break
        out.append(item.group(1).strip().strip("'\""))
    return out


def citation_kind(entry):
    """"url", "path", or "freetext" for one citation. A path starts with / ~ ./ ../, or
    contains a slash, or ends in a file extension; anything with a space that is not
    anchored as a path is prose."""
    if re.match(r"^[a-z][a-z0-9+.-]*://", entry, re.I) or entry.startswith("mailto:"):
        return "url"
    if entry.startswith(("/", "~", "./", "../")):
        return "path"
    # a date or a date range ("2026-10-27/28", "2026-07-22/2026-07-23") is prose, not a path
    if re.match(r"^\d{4}-\d{2}-\d{2}(/(\d{4}-)?(\d{2}-)?\d{1,2})?$", entry.strip()):
        return "freetext"
    # an extension holds a letter: "19.3" or "3.2.1" (a section number) is prose, not a file
    if " " in entry or ("/" not in entry and not re.search(r"\.(?=[A-Za-z0-9]*[A-Za-z])[A-Za-z0-9]{1,5}$", entry)):
        return "freetext"
    return "path"


def frontmatter_sources(text, key=None):
    """fm_sources against a whole page."""
    block = re.match(r"^---\n(.*?)\n---", text, re.S)
    return fm_sources(block.group(1), key) if block else []


def fm_aliases(fm_text):
    """Names a page answers to. Shared by lint-core (collisions) and wanted-pages
    (resolution) so the two can never disagree."""
    return fm_list(fm_text, "aliases")


def frontmatter_values(text, key):
    """fm_list against a whole page, frontmatter block located for you."""
    block = re.match(r"^---\n(.*?)\n---", text, re.S)
    return fm_list(block.group(1), key) if block else []


def is_memory(f):
    return f.startswith("projects/") and "/memory/" in f


def contract_gaps(kb, engine_hooks=None):
    """The rules of the current agent contract (templates/tree/AGENTS.md, one `- **Lead.**` bullet
    each) that the wiki's own AGENTS.md lacks, by their bold lead. None when there is no
    template to compare with (a vendored engine ships none); ["(no AGENTS.md)"] when the wiki
    has no contract at all. The wiki's file is the owner's: this only reports."""
    tpl = os.path.join(engine_hooks or os.path.dirname(os.path.abspath(__file__)), "..",
                       "templates", "tree", "AGENTS.md")
    try:
        with open(tpl, encoding="utf-8") as fh:
            leads = re.findall(r"(?m)^- \*\*(.+?)\*\*", fh.read())
    except OSError:
        return None
    try:
        with open(os.path.join(kb, "AGENTS.md"), encoding="utf-8", errors="replace") as fh:
            have = fh.read()
    except OSError:
        return ["(no AGENTS.md)"]
    norm = lambda s: re.sub(r"\W+", " ", s).strip().lower()  # noqa: E731
    have_n = norm(have)
    return [lead for lead in leads if norm(lead) not in have_n]


def supersede_marker(text):
    """True if a page carries the supersede token: a `Status: Superseded` line, or
    `superseded_by:` in its real frontmatter block. Fences and inline code are
    stripped first so a page that merely DOCUMENTS the convention is not itself
    marked superseded. Shared by lint-core (chain/stale-pointer checks) and
    wiki-query (rank down-weighting) so the two never disagree about the token.
    """
    stripped = re.sub(r"(?s)(```|~~~).*?(\1|\Z)", "", text)
    stripped = re.sub(r"`[^`]*`", "", stripped)
    if re.search(r"(?im)^\s*Status:\s*Superseded", stripped):
        return True
    fmblock = re.match(r"^---\n(.*?)\n---", text, re.S)
    return bool(fmblock and re.search(r"^superseded_by:\s*\S", fmblock.group(1), re.M))


def mention_index(kb, cfg, files):
    """Linkable page titles, lowercased title -> (display title, path).

    Shared by the missed-link advisory and the linker that fixes it, so the two can
    never disagree about what counts as a mention. Titles under 6 chars and configured
    stopwords over-fire, so both are dropped; `missed_link_short` names the short titles
    distinctive enough to check anyway.
    """
    stop = {s.lower() for s in cfg["missed_link_stop"]}
    short = {s.lower() for s in cfg["missed_link_short"]}
    entity_dirs = tuple(cfg["entity_dirs"])
    out = {}
    for f in files:
        if not f.startswith(entity_dirs) or os.path.basename(f) == "index.md":
            continue
        head = read(kb, f)[:1000]
        m = re.search(r"^title:\s*(.+)$", head, re.M)
        if m:
            t = m.group(1).strip()
            if (len(t) >= 6 or t.lower() in short) and t.lower() not in stop:
                out.setdefault(t.lower(), (t, f))
    return out


def strip_markup(t):
    """Body prose with frontmatter, code and existing links removed, so a term already
    linked (or merely quoted in code) never reads as a missed mention."""
    t = re.sub(r"^---\n.*?\n---\n", "", t, flags=re.S)
    t = re.sub(r"```.*?```", "", t, flags=re.S)
    t = re.sub(r"`[^`]*`", "", t)
    t = re.sub(r"\[\[[^\]]*\]\]", "", t)
    return re.sub(r"\[[^\]]*\]\([^)]*\)", "", t)


def linked_targets(page, raw):
    """Wiki-root-relative paths that `page` already links to."""
    out = set()
    for tgt in re.findall(r"\]\(([^)#\s]+)", raw):
        p = (tgt if tgt.startswith("/")
             else os.path.normpath(os.path.join(os.path.dirname(page), tgt)).replace(os.sep, "/"))
        out.add(p.lstrip("/"))
    return out


@functools.lru_cache(maxsize=None)  # one compile per title, not per page x title
def mention_re(term):
    # Case-SENSITIVE. Page titles are proper nouns, and a lowercase occurrence usually is
    # not the entity: "a tableau annotation" names a Kubernetes resource, not the product.
    # Matching loosely here would have the linker rewrite those.
    return re.compile(r"(?<![\w-])" + re.escape(term) + r"(?![\w-])")


def missed_mentions(kb, cfg, files):
    """Yield (prose_page, display_title, target_page, raw_text) once per target a page
    names in prose but never links. One link per page satisfies it, so a page already
    linking the target is skipped no matter how often it names it."""
    index = mention_index(kb, cfg, files)
    prose_dirs = tuple(cfg["prose_dirs"])
    for f in files:
        if not f.startswith(prose_dirs) or os.path.basename(f) == "index.md":
            continue
        if f.endswith(".base"):
            continue
        yield from missed_mentions_text(index, f, read(kb, f))


def missed_mentions_text(index, f, raw):
    """missed_mentions for one page given its text, so a caller can judge another
    version of the page (HEAD's) with the same index."""
    plain = strip_markup(raw)
    linked = linked_targets(f, raw)
    seen = set()
    for term, (disp, page) in index.items():
        if f == page or page in seen or page in linked:
            continue
        # match on the display title: the index key is lowercased for dedup only. The
        # substring test is a cheap prefilter; the regex adds the word boundaries.
        if disp not in plain or not mention_re(disp).search(plain):
            continue
        seen.add(page)
        yield f, disp, page, raw


# ---- hook context budget (SessionStart, SubagentStart) ----
# Claude Code saves a hook string over this many chars to a file; the model sees 2000 and a path.
CONTEXT_HARD_MAX = 10000


def context_cap(cfg):
    """(cap, warning or None): context_max_chars, default 9000, clamped to CONTEXT_HARD_MAX."""
    dflt = DEFAULTS["context_max_chars"]
    raw = cfg.get("context_max_chars", dflt)
    if isinstance(raw, bool) or not isinstance(raw, int) or raw <= 0:
        return dflt, f"context_max_chars must be a positive whole number, got {raw!r}; using {dflt}"
    if raw > CONTEXT_HARD_MAX:
        return CONTEXT_HARD_MAX, (f"context_max_chars {raw} is over the harness limit "
                                  f"{CONTEXT_HARD_MAX}; using {CONTEXT_HARD_MAX}")
    return raw, None


def edge_strip(texts, lead=False, tail=None, suffix=""):
    """Per-block form of ''.join(texts) stripped at its edges, then `suffix` added: lead=True
    strips leading whitespace; tail=None leaves the end, "ws" strips trailing whitespace, any
    other string strips those chars. A block emptied by the strip passes it to its neighbour."""
    out = list(texts)
    if lead:
        for i, t in enumerate(out):
            out[i] = t.lstrip()
            if out[i]:
                break
    if tail is not None:
        for i in range(len(out) - 1, -1, -1):
            out[i] = out[i].rstrip() if tail == "ws" else out[i].rstrip(tail)
            if out[i]:
                break
    if suffix:
        for i in range(len(out) - 1, -1, -1):
            if out[i]:
                out[i] += suffix
                break
    return out


def step_texts(contexts, sep="\n\n"):
    """Blocks whose concatenation is sep.join(contexts) exactly."""
    return [c + sep for c in contexts[:-1]] + contexts[-1:]


def _budget_note(b, state):
    verb = "cut" if state == "cut" else "dropped"
    return f"(context over budget: {verb} {b['name']}; see: {b['how']})"


def fit_context(blocks, cap):
    """Fit blocks into `cap` chars. blocks: [{"name", "text", "prio", "how"}] in output order;
    a lower prio is kept longer. Under the cap: the plain concatenation, untouched. Over it: the
    longest prefix of the priority order that fits with one note line per left-out block; the
    first block left out is cut at a line boundary instead when it alone exceeds the cap.
    Returns (text, report); report["blocks"] gives each block's chars and state."""
    report = [{"name": b["name"], "how": b.get("how", ""), "chars": len(b["text"]),
               "state": "kept"} for b in blocks]
    total = sum(r["chars"] for r in report)
    res = {"total": total, "cap": cap, "blocks": report, "dropped": [], "cut": []}
    if cap <= 0:                   # no room at all: a slice end below zero counts from the end
        for r in report:
            r["state"] = "dropped"
            res["dropped"].append(r["name"])
        return "", res
    if total <= cap:
        return "".join(b["text"] for b in blocks), res
    order = sorted(range(len(blocks)), key=lambda i: (blocks[i].get("prio", 0), i))
    texts = {i: b["text"] for i, b in enumerate(blocks)}

    def assemble(keep, states):
        body = "".join(texts[i] for i in range(len(blocks)) if i in keep)
        notes = [_budget_note(blocks[i], states[i]) for i in range(len(blocks)) if i in states]
        return body + ("\n".join(notes) + "\n" if notes else "")

    k = len(order)
    while k > 0:
        states = {i: "dropped" for i in order[k:]}
        if len(assemble(set(order[:k]), states)) <= cap:
            break
        k -= 1
    states = {i: "dropped" for i in order[k:]}
    if k < len(order) and len(blocks[order[k]]["text"]) > cap:
        i = order[k]
        states[i] = "cut"
        room = cap - len(assemble(set(order[:k]), states))
        if room > 0:
            piece = blocks[i]["text"][:room]
            nl = piece.rfind("\n")
            texts[i] = piece[:nl + 1] if nl >= 0 else piece
            k += 1
        else:
            states[i] = "dropped"
    text = assemble(set(order[:k]), states)
    if len(text) > cap:            # the kept prefix and its notes alone exceed the cap
        nl = text.rfind("\n", 0, cap)
        text = text[:nl + 1] if nl >= 0 else text[:cap]
    for i, st in states.items():
        report[i]["state"] = st
        res["cut" if st == "cut" else "dropped"].append(blocks[i]["name"])
    return text, res


def budget_warning(label, res):
    """The one systemMessage line for an over-budget context, or None when it fit."""
    names = res["dropped"] + [f"{n} (cut)" for n in res["cut"]]
    if not names:
        return None
    return f"{label} over budget: {res['total']} of {res['cap']} chars; dropped: {', '.join(names)}"


def cap_message(msg, cap):
    """A systemMessage held to `cap` chars."""
    if len(msg) <= cap:
        return msg
    tail = f" ... ({len(msg) - cap} more chars cut to fit context_max_chars)"
    return (msg[:max(0, cap - len(tail))] + tail)[:max(0, cap)]


# ---- session-context ceilings per provider (context_blocks) ----
# A wiki opts in by setting context_blocks in wiki.config.json: {provider ID: ceiling in chars}.
# Provider IDs: ext:<extension>:<step id> for an extension's session-context step, and
# status.d/<file> for a drop-in. The commit gate checks the declarations from the staged
# snapshot and runs no provider; session start leaves out a provider with no ceiling. A wiki
# without the key behaves as before.
# Chars kept for core's own text (root line, recovery and health notes, budget notes): the
# ceilings plus this must fit the effective cap.
CONTEXT_CORE_RESERVE = 1500
_STEP_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*\Z")


def context_blocks(cfg):
    """{provider ID: ceiling} when the wiki opted in with a map, else None."""
    raw = cfg.get("context_blocks")
    return raw if isinstance(raw, dict) else None


def context_ceilings(cfg):
    """(valid {provider ID: ceiling} or None when not opted in, [problem]) for session start:
    a ceiling that is not a positive whole number is left out and named (the gate refuses it;
    at runtime it is a local edit, and one bad entry must not cost the rest)."""
    raw = context_blocks(cfg)
    if raw is None:
        return None, []
    ok, bad = {}, []
    for pid, v in raw.items():
        if isinstance(v, bool) or not isinstance(v, int) or v <= 0:
            bad.append(f"{pid} ceiling must be a positive whole number, got {v!r}")
        else:
            ok[pid] = v
    return ok, bad


def step_provider(ext_name, index, step_id):
    """(provider ID, None) for an extension's session-context step (index counts from 1), or
    (None, why it has none)."""
    where = f"ext:{ext_name}: session-context step {index}"
    if step_id is None or step_id == "":
        return None, f"{where} has no id"
    if not isinstance(step_id, str) or not _STEP_ID.match(step_id):
        return None, (f"{where} id {step_id!r} is not letters, digits, '_', '.' or '-' "
                      f"(starting with a letter or digit)")
    return f"ext:{ext_name}:{step_id}", None


def context_providers(kb, cfg, staged=False):
    """({provider ID: where it is declared}, [(problem, where)]) for every session-context
    provider: enabled extensions' steps (manifests from git's index when staged at the gate)
    and tracked status.d/*.sh drop-ins. Reads declarations only; runs nothing."""
    import ext  # noqa: PLC0415  (ext imports this module)
    ids, probs = {}, []
    for name, d, man, prob in ext.discover(kb, cfg, staged=staged):
        mpath = os.path.join(d, "ext.json")
        where = os.path.relpath(mpath, kb).replace(os.sep, "/") \
            if os.path.abspath(mpath).startswith(os.path.abspath(kb) + os.sep) else mpath
        if prob or not man:
            # The extension check reads the working tree; the commit is judged by its own copy.
            if staged and prob:
                probs.append((prob, where))
            continue
        phases = man.get("phases", {})
        if not isinstance(phases, dict):
            probs.append((f"ext:{name}: phases must be an object", where))
            continue
        steps = phases.get("session-context") or []
        if not isinstance(steps, list):
            probs.append((f"ext:{name}: session-context must be a list of steps", where))
            continue
        seen = {}
        for i, step in enumerate(steps, 1):
            pid, why = step_provider(name, i, step.get("id") if isinstance(step, dict) else None)
            if why:
                probs.append((why, where))
            elif pid in seen:
                probs.append((f"{pid}: session-context steps {seen[pid]} and {i} share one id",
                              where))
            else:
                seen[pid] = i
                ids[pid] = where
    # The drop-ins the commit records: the tree the index would commit (an intent-to-add
    # entry is not in it), named by the rule session start uses.
    tree = subprocess.run(["git", "write-tree"], cwd=kb, capture_output=True, text=True)
    if tree.returncode != 0:
        raise RuntimeError(f"git write-tree failed: {tree.stderr.strip()}")
    r = subprocess.run(["git", "ls-tree", "-z", tree.stdout.strip(), "--", "status.d/"],
                       cwd=kb, capture_output=True)
    if r.returncode != 0:
        raise RuntimeError(f"git ls-tree status.d failed: {r.stderr.decode('utf-8', 'replace').strip()}")
    for entry in r.stdout.decode("utf-8", "replace").split("\0"):
        meta, _, rel = entry.partition("\t")
        if meta.split(" ")[1:2] == ["blob"] and rel.startswith("status.d/") \
                and dropin_name_ok(rel[len("status.d/"):]):
            ids[rel] = rel
    return ids, probs


def dropin_name_ok(name):
    """A status.d entry session start runs in a wiki with context_blocks: a file name, not
    hidden, ending in .sh (case-sensitive on every platform)."""
    return bool(name) and "/" not in name and not name.startswith(".") and name.endswith(".sh")


def context_block_problems(kb):
    """The commit gate's findings for context_blocks, one line each ([] when the wiki has not
    opted in). Judges the snapshot load_config reads (staged at the gate)."""
    if os.environ.get("WIKI_CHECK_INDEX") == "1":
        # The config the commit records, read once: never the working tree's.
        r = subprocess.run(["git", "ls-files", "-z", "--", "wiki.config.json"], cwd=kb,
                           capture_output=True)
        if r.returncode != 0:
            raise RuntimeError("git ls-files wiki.config.json failed")
        if b"wiki.config.json" not in r.stdout.split(b"\0"):
            return []           # the commit records no config, so nothing opted in
        r = subprocess.run(["git", "show", ":wiki.config.json"], cwd=kb, capture_output=True)
        if r.returncode != 0:
            raise RuntimeError("the staged wiki.config.json cannot be read")
        try:
            user = json.loads(r.stdout.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return []           # ignored everywhere, as load_config ignores it
        if not isinstance(user, dict) or "context_blocks" not in user:
            return []
        cfg = dict(DEFAULTS)
        cfg.update(user)
    elif not config_sets(kb, "context_blocks"):
        return []
    else:
        cfg = load_config(kb)
    raw = cfg.get("context_blocks")
    if not isinstance(raw, dict):
        return [f"context_blocks must be a map of provider ID to its ceiling in chars, got "
                f"{raw!r}; remove the key to turn the check off"]
    out, total = [], 0
    for pid, v in raw.items():
        if isinstance(v, bool) or not isinstance(v, int) or v <= 0:
            out.append(f"{pid} ceiling must be a positive whole number, got {v!r}")
        else:
            total += v
    ids, probs = context_providers(kb, cfg, staged=True)
    out += [f"{why} in {where}" for why, where in probs]
    out += [f"{pid} has no ceiling in context_blocks (declared in {where})"
            for pid, where in ids.items() if pid not in raw]
    out += [f"{pid} names no provider: no enabled extension's session-context step or tracked "
            f"status.d drop-in has this ID; remove it" for pid in raw if pid not in ids]
    cap, _ = context_cap(cfg)
    if total + CONTEXT_CORE_RESERVE > cap:
        out.append(f"ceilings sum to {total} chars; with the core reserve of "
                   f"{CONTEXT_CORE_RESERVE} that is over the cap of {cap} by "
                   f"{total + CONTEXT_CORE_RESERVE - cap}; lower a ceiling")
    return out


def hold_to_ceiling(text, ceiling, cmd):
    """(text, state) of one provider's block held to `ceiling` chars. Under it: unchanged,
    "kept". Over it: the longest run of whole lines that fits with a pointer line
    "(cut: N more chars; the whole block: CMD)", "cut"; when the pointer alone does not fit:
    "", "over" (the caller tells the owner where to see it)."""
    if len(text) <= ceiling:
        return text, "kept"

    def pointer(keep):
        return f"(cut: {len(text) - keep} more chars; the whole block: {cmd})\n\n"
    end = text.rfind("\n", 0, ceiling)
    while end >= 0:                 # the last line boundary whose pointer still fits
        if end + 1 + len(pointer(end + 1)) <= ceiling:
            return text[:end + 1] + pointer(end + 1), "cut"
        end = text.rfind("\n", 0, end)
    if len(pointer(0)) <= ceiling:
        return pointer(0), "cut"
    return "", "over"


def recovery_index(pids, template, room):
    """One line naming blocks that left the context and how to see each (`template` with ID
    standing for the provider ID), held to `room` chars by naming fewer and counting the rest;
    "" when nothing fits. `template` may be a list, tried in order (the full command first,
    then shorter forms)."""
    for tpl in (template if isinstance(template, list) else [template]):
        for k in range(len(pids), 0, -1):
            names = ", ".join(pids[:k]) + (f" (+{len(pids) - k} more)" if k < len(pids) else "")
            line = (f"{len(pids)} block(s) over their ceilings, not shown: {names}"
                    + (f"; see one with: {tpl}" if tpl else ""))
            if len(line) <= room:
                return line
    return ""


def failure_excerpt(head, log, path, room, report=False):
    """The auto-commit failure block in at most `room` chars where it can be: `head`, the
    log's first lines indented, and a pointer to the whole log at `path`. With report=True,
    (text, number of log lines left out)."""
    lines = ["  " + ln for ln in log.rstrip("\n").split("\n")] if log.strip("\n") else []
    def build(k):
        more = len(lines) - k
        tail = (f"  ({more} more line(s); the whole log: {path})" if more
                else f"  (the log: {path})")
        return head + "".join(ln + "\n" for ln in lines[:k]) + tail + "\n\n"
    k = len(lines)
    while k > 0 and len(build(k)) > room:
        k -= 1
    return (build(k), len(lines) - k) if report else build(k)


# ---- session-context events (context_blocks): what session start cut, for a daily scan ----
# A cut happens in one session (one repository, one date); a scan the next morning from the
# wiki directory would render other rows. So session start records each start and each block
# it cut or left out, machine-local inside the git dir, and `lint.py --scheduled` reports them.
CONTEXT_EVENTS_KEEP = 500
EVENT_FIELDS = ("time", "id", "state", "raw", "ceiling", "delivered", "repo")


def context_events_path(kb):
    r = subprocess.run(["git", "-C", kb, "rev-parse", "--absolute-git-dir"], capture_output=True,
                       text=True, encoding="utf-8", errors="replace")
    gd = r.stdout.strip() if r.returncode == 0 else ""
    return os.path.join(gd, "compendium", "context-events.tsv") if gd else ""


def record_context_events(kb, rows):
    """Append event rows (tuples in EVENT_FIELDS order), keeping the newest CONTEXT_EVENTS_KEEP.
    Best-effort: session start never fails over its own record."""
    path = context_events_path(kb)
    if not path or not rows:
        return
    clean = ["\t".join(str(v).replace("\t", " ").replace("\n", " ").replace("\r", " ")
                       for v in row) for row in rows]
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with _event_lock(path + ".lock") as held:
            if not held:
                return
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    old = fh.read().splitlines()
            except OSError:
                old = []
            keep = (old + clean)[-CONTEXT_EVENTS_KEEP:]
            tmp = path + ".tmp"     # one name: only the lock holder writes it
            try:
                with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
                    fh.write("\n".join(keep) + "\n")
                os.replace(tmp, path)
            finally:
                if os.path.lexists(tmp):
                    os.remove(tmp)
    except Exception:   # a record is never worth a failed session start
        pass


class _event_lock:
    """An OS advisory lock on `path` (flock; msvcrt on Windows), released when its holder
    exits, so a writer that died leaves nothing to clear. Waits up to `wait` seconds; yields
    False when the lock cannot be had (busy past the wait, or a path that cannot be opened)."""

    def __init__(self, path, wait=3.0):
        self.path, self.wait, self.fd = path, wait, None

    def __enter__(self):
        try:
            self.fd = os.open(self.path, os.O_RDWR | os.O_CREAT, 0o644)
        except OSError:
            return False
        deadline = time.monotonic() + self.wait
        while True:
            try:
                if os.name == "nt":
                    import msvcrt
                    msvcrt.locking(self.fd, msvcrt.LK_NBLCK, 1)
                else:
                    import fcntl
                    fcntl.flock(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except OSError as e:
                # Busy: BlockingIOError from flock; msvcrt reports it as a plain OSError.
                if not (os.name == "nt" or isinstance(e, (BlockingIOError, PermissionError))) \
                        or time.monotonic() > deadline:
                    break
                time.sleep(0.02)
        os.close(self.fd)
        self.fd = None
        return False

    def __exit__(self, *exc):
        if self.fd is not None:
            os.close(self.fd)     # closing releases the lock
        return False


_EVENT_TIME = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
_EVENT_NUM = re.compile(r"[0-9]{1,9}")


def read_context_events(kb, since):
    """Event dicts with time at or after `since` (UTC "YYYY-MM-DDTHH:MM:SSZ"; git dates have
    whole seconds, so an event in the cutoff's own second counts). A malformed row is skipped;
    raw, ceiling and delivered come back as ints."""
    path = context_events_path(kb)
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            lines = fh.read().splitlines()
    except (OSError, TypeError):
        return []
    out = []
    for ln in lines:
        parts = ln.split("\t")
        if len(parts) != len(EVENT_FIELDS):
            continue
        ev = dict(zip(EVENT_FIELDS, parts))
        if not _EVENT_TIME.fullmatch(ev["time"]) or not ev["id"] or not all(
                _EVENT_NUM.fullmatch(ev[k]) for k in ("raw", "ceiling", "delivered")):
            continue
        try:
            datetime.datetime.strptime(ev["time"], "%Y-%m-%dT%H:%M:%SZ")
        except ValueError:
            continue
        for k in ("raw", "ceiling", "delivered"):
            ev[k] = int(ev[k])
        if ev["time"] >= since:
            out.append(ev)
    return out
