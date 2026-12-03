"""worktracklib — the worktrack extension's library: core's stable API plus work tracking.

Scripts in this extension `import worktracklib as wikilib`. This module locates core's wikilib,
re-exports only the names core promises extensions (wikilib.STABLE_API), and adds the work-
tracking helpers that used to live in core: the initiative schema rules, the owner queue,
standing aims and the log-guard defaults. A script that reaches for any other core name fails
at once instead of drifting with core's internals.

Where core is found, first hit wins:
  1. $WIKI_CORE_LIB (the core extension runner sets it for every phase);
  2. <this dir>/../../../hooks (vendored into <wiki>/.wiki/ext/worktrack/ -> <wiki>/hooks/);
  3. <root>/hooks for a root named on the command line (--root X, or the first argument that
     is a directory), then $CLAUDE_PLUGIN_OPTION_WIKI_ROOT, $WIKI_ROOT, ~/wiki.

Config: worktrack settings live under "worktrack" in wiki.config.json; the old top-level keys
still work (load_config overlays the block onto the top level, block winning).
"""
import datetime
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORKTRACK_KEYS = ("initiative_schema", "log_guard", "aims", "planning_active_days", "repos_root")


def _core_candidates():
    env = os.environ.get("WIKI_CORE_LIB")
    if env:
        yield env
    yield os.path.normpath(os.path.join(HERE, "..", "..", "..", "hooks"))
    argv = sys.argv[1:]
    for i, a in enumerate(argv):
        if a == "--root" and i + 1 < len(argv):
            yield os.path.join(os.path.expanduser(argv[i + 1]), "hooks")
        elif a.startswith("--root="):
            yield os.path.join(os.path.expanduser(a.split("=", 1)[1]), "hooks")
    for a in argv:
        if not a.startswith("-") and os.path.isdir(os.path.expanduser(a)):
            yield os.path.join(os.path.expanduser(a), "hooks")
    for v in (os.environ.get("CLAUDE_PLUGIN_OPTION_WIKI_ROOT"), os.environ.get("WIKI_ROOT"), "~/wiki"):
        if v:
            yield os.path.join(os.path.expanduser(v), "hooks")


def _load_core():
    too_old = None
    for d in _core_candidates():
        lib = os.path.join(d, "wikilib.py")
        if not os.path.isfile(lib):
            continue
        try:
            with open(lib, encoding="utf-8") as fh:
                if "\nSTABLE_API = " not in fh.read():
                    # A pre-split engine where this wiki's engine was expected: stop rather
                    # than borrow some other wiki's engine further down the list.
                    too_old = d
                    break
        except OSError:
            continue
        sys.path.insert(0, d)
        import wikilib as core  # noqa: E402
        return core
    if too_old:
        sys.stderr.write(f"worktrack: the wiki engine in {too_old} predates extensions; refresh "
                         "the core engine (wiki-vendor --install), then retry\n")
    else:
        sys.stderr.write("worktrack: cannot find the wiki engine (hooks/wikilib.py); set "
                         "WIKI_CORE_LIB or pass the wiki root\n")
    raise SystemExit(2)


core = _load_core()
STABLE_API = tuple(getattr(core, "STABLE_API", ()))
for _name in STABLE_API:
    globals()[_name] = getattr(core, _name)
CORE_LIB = os.path.dirname(os.path.abspath(core.__file__))

if "changed_on" not in STABLE_API:          # a core older than its OKF v0.3 fields
    def changed_on(fm_text):
        v = frontmatter_value(fm_text, "timestamp") or ""   # noqa: F821 (re-exported above)
        return v.strip().strip("'\"")[:10]

DEFAULT_ACTOR = "process:compendium"    # OKF v0.3 §7 actor; matches core's default


def generated_line(at):
    """The `generated:` line for a page this extension creates (OKF v0.3)."""
    return f'generated: {{by: "{DEFAULT_ACTOR}", at: "{at}"}}'


def load_config(kb):
    """Core's config with the "worktrack" block overlaid on the top level."""
    cfg = dict(core.load_config(kb))
    block = cfg.get("worktrack")
    if isinstance(block, dict):
        cfg.update(block)
    return cfg


# ---- YAML helpers the schema rules need (copied, not part of core's promise) ----

NULLISH = {"~", "null", "Null", "NULL", "''", '""'}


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


def _present(fm, key):
    """A scalar field as YAML reads it: comment dropped, one pair of quotes removed, a block
    scalar (|, >) or a plain scalar continued on indented lines joined into one string."""
    m = re.search(r"^" + re.escape(key) + r":[ \t]*(.*)\n?((?:[ \t]+\S.*\n?)*)", fm + "\n", re.M)
    if not m:
        return None
    head, more = strip_yaml_comment(m.group(1)).strip(), m.group(2)
    if re.fullmatch(r"[|>][+-]?", head):
        head = ""
    v = " ".join([head] + [l.strip() for l in more.splitlines() if l.strip()]).strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
        v = v[1:-1]
    return None if v in NULLISH or v == "" else v


# ---- log guard ----

LOG_GUARD_DEFAULTS = {
    "enabled": False,
    "work_commands": ["git commit", "gh pr create", "gh pr merge"],
    "log_commands": ["wiki-fm set", "journal-append"],
    "log_dirs": ["initiatives/", "journal/"],
    "work_writes": False,
    "ignore_write_prefixes": ["/tmp/", "/private/tmp/", "/var/folders/"],
    "min_work": 1,
}


def log_guard_config(cfg):
    out = dict(LOG_GUARD_DEFAULTS)
    user = cfg.get("log_guard") or {}
    if isinstance(user, dict):
        out.update(user)
    return out


# ---- board initiatives ----

def _board_initiative(fm):
    return core.frontmatter_value(fm, "type") == "initiative" \
        and core.frontmatter_value(fm, "board") != "false"


def previous_frontmatter(kb, rel, index=False, renames=None):
    """HEAD frontmatter of `rel` (following a staged rename), or "" when the page is new or
    was not a board initiative at HEAD, so entering the board counts as a transition."""
    fm = core.previous_frontmatter(kb, rel, index=index, renames=renames)
    return fm if _board_initiative(fm) else ""


def active_count(kb, index=False, extra=None):
    """Board initiatives whose assignment_status is `active`, read from the index when
    index=True. `extra` ({rel: fm}) supplies pages whose content is not on disk yet."""
    extra = dict(extra or {})
    n = 0
    for f in core.git_files(kb):
        if not f.startswith("initiatives/") or os.path.basename(f) == "index.md":
            continue
        fm = extra.pop(f, None)
        if fm is None:
            from_index = index and os.environ.get("WIKI_CHECK_INDEX") != "1"   # else read() has it
            fm = core.fm_block(core.git_text(kb, f, "") if from_index else core.read(kb, f))
        if _board_initiative(fm) and core.frontmatter_value(fm, "assignment_status") == "active":
            n += 1
    for f, fm in extra.items():
        if f.startswith("initiatives/") and _board_initiative(fm) \
                and core.frontmatter_value(fm, "assignment_status") == "active":
            n += 1
    return n


def initiative_issues(schema, fm, prev_fm=None, active_count=None):
    """Per-page initiative schema violations as (field, message) pairs. `fm` is the bare
    frontmatter block. Shared by the commit gate and the frontmatter validator so the two
    cannot disagree about what a page owes.

    Transition rules need `prev_fm`: the page's frontmatter before this change ("" for a
    new page). None skips them. `required_at_status` ({"done": ["verify"]}) fails a page
    that reaches the status without the field, or that already had it and drops it; a page
    that was already in that status without the field is grandfathered. `active_max` fails
    a page becoming `active` when `active_count` (this page included) exceeds the cap."""
    def wc(s):
        return len(s.split()) if s else 0

    get = lambda k: _present(fm, k)  # noqa: E731
    kinds = set(schema.get("assignment_kind", []))
    statuses = set(schema.get("assignment_status", []))
    waiting = set(schema.get("waiting_on", []))
    kind, status, wo, ask = get("assignment_kind"), get("assignment_status"), \
        get("waiting_on") or "none", get("ask")
    out = []
    if kinds and kind not in kinds:
        out.append(("assignment_kind", f"missing or not in {sorted(kinds)}"))
    if statuses and status not in statuses:
        out.append(("assignment_status", f"missing or not in {sorted(statuses)}"))
    prio, prio_set = get("priority"), get("priority_set")
    if prio is not None:
        if not re.fullmatch(r"[1-9]", prio):
            out.append(("priority", f"'{prio}' is not a rank from 1 to 9"))
        if not prio_set:
            out.append(("priority_set", "required because priority is set"))
    if prio_set and not re.fullmatch(r"\d{4}-\d\d-\d\d", prio_set):
        out.append(("priority_set", f"'{prio_set}' is not a date (YYYY-MM-DD)"))
    if kind == "pitch" and not get("cycle"):
        out.append(("cycle", "required because assignment_kind is pitch"))
    if waiting and wo not in waiting:
        out.append(("waiting_on", f"'{wo}' not in {sorted(waiting)}"))
    if wo != "none" and not ask:
        out.append(("ask", f"required because waiting_on is '{wo}', not 'none'"))
    for field, cap_key in (("summary", "summary_max_words"), ("next", "next_max_words"),
                           ("verify", "verify_max_words"), ("ask", "ask_max_words")):
        cap, val = schema.get(cap_key, 0), get(field)
        if cap and val and wc(val) > cap:
            out.append((field, f"{wc(val)}w > {cap}w cap"))
    for field in schema.get("list_fields", []):
        m = re.search(rf"^{re.escape(field)}:[ \t]*(.*)$", fm, re.M)
        if not m:
            continue
        val = strip_yaml_comment(m.group(1)).strip()
        if val == "":
            if not re.search(rf"^{re.escape(field)}:[ \t]*\n(?:[ \t]+- .*\n?)+", fm + "\n", re.M):
                out.append((field, "must be a list: [\"a\", \"b\"] or a block of '  - ' items"))
            continue
        if not (val.startswith("[") and val.endswith("]")):
            out.append((field, f"must be a list such as [\"{val.strip(chr(34))}\"], not a bare value"))
    if prev_fm is None:
        return out
    prev_status = _present(prev_fm, "assignment_status") if prev_fm else None
    if prev_fm and prio != _present(prev_fm, "priority") \
            and prio_set == _present(prev_fm, "priority_set"):
        out.append(("priority_set", "a priority change needs the date the owner stated it "
                    "(set priority_set in the same edit)"))
    for at_status, fields in (schema.get("required_at_status") or {}).items():
        if status != at_status:
            continue
        for field in fields:
            if get(field):
                continue
            had = bool(prev_fm) and bool(_present(prev_fm, field))
            if prev_status != at_status:
                out.append((field, f"required when assignment_status becomes '{at_status}'"))
            elif had:
                out.append((field, f"cannot be removed while assignment_status is '{at_status}'"))
    cap = schema.get("active_max") or 0
    if cap and active_count is not None and status == "active" and prev_status != "active" \
            and active_count > cap:
        out.append(("assignment_status",
                    f"activating makes {active_count} active > {cap} cap "
                    f"(active_max); park another initiative first"))
    return out


# ---- owner queue ----

def queue_count(kb, owner, extra=None):
    """Items in the owner's queue: board initiatives waiting on the owner plus the bullets of
    open-asks/<owner>.md. `extra` ({rel: fm}) overrides pages not on disk yet. Read through
    core.read, so the commit gate counts the index being committed."""
    extra = dict(extra or {})
    n = 0
    for f in core.git_files(kb):
        if not f.startswith("initiatives/") or os.path.basename(f) == "index.md":
            continue
        fm = extra.pop(f, None)
        if fm is None:
            fm = core.fm_block(core.read(kb, f))
        if _board_initiative(fm) and (core.frontmatter_value(fm, "waiting_on") or "none") == owner:
            n += 1
    for f, fm in extra.items():
        if f.startswith("initiatives/") and _board_initiative(fm) \
                and (core.frontmatter_value(fm, "waiting_on") or "none") == owner:
            n += 1
    return n + len(re.findall(r"(?m)^- ", core.read(kb, f"open-asks/{owner}.md")))


def queue_owner(schema):
    """(waiting_on key, display label) for the wiki owner's personal queue; the owner's
    file-level asks live at open-asks/<key>.md."""
    key = (schema or {}).get("owner", "owner")
    return key, (schema or {}).get("owner_label", key.capitalize())


QUEUE_LINE_RE = re.compile(r"^- \[( |x|X)\] (\d{4}-\d\d-\d\d) · ([^·\n]+?) · ")
QUEUE_INIT_RE = re.compile(r"\]\((?:\.\./)?initiatives/([A-Za-z0-9._-]+)\.md(?:#[^)]*)?\)")


def parse_queue(text):
    """Bullets of an owner queue file as dicts: start/end line indexes (end exclusive), raw
    text, checked, date (str or None), source (who asked, or None), initiatives (slugs linked
    after the bullet's last '→', its owners; mentions before it do not count). A bullet runs
    until the next bullet, a blank line or a heading; fenced code blocks are skipped."""
    lines = text.split("\n")
    items, i, fence = [], 0, False
    while i < len(lines):
        if lines[i].lstrip().startswith("```"):
            fence = not fence
            i += 1
            continue
        if fence or not lines[i].startswith("- "):
            i += 1
            continue
        j = i + 1
        while j < len(lines) and lines[j][:1] in (" ", "\t") and lines[j].strip():
            j += 1
        raw = "\n".join(lines[i:j])
        m = QUEUE_LINE_RE.match(lines[i])
        owners = raw.rsplit("→", 1)[1] if "→" in raw else ""
        items.append({
            "start": i, "end": j, "raw": raw,
            "checked": bool(m and m.group(1) in "xX"),
            "date": m.group(2) if m else None,
            "source": m.group(3).strip() if m else None,
            "initiatives": QUEUE_INIT_RE.findall(owners),
        })
        i = j
    return items


# ---- standing aims ----

AIM_LINE = re.compile(
    r"^- (?P<id>aim:[a-z0-9][a-z0-9-]*) · (?P<date>\d{4}-\d{2}-\d{2}) · (?P<text>.+?) · "
    r"carried by: (?P<carrier>none|\[[^\]]+\]\([^)\s]+\)) · reviewed: (?P<reviewed>\d{4}-\d{2}-\d{2})"
    r"(?P<superseded> · superseded \d{4}-\d{2}-\d{2})?$")


def parse_aims(kb, cfg, text=None):
    """Standing aims from the configured section. Returns (aims, errors). Each aim:
    id, date, text, carrier (wiki-relative path or None), reviewed, superseded (bool),
    carrier_status (the carrier's assignment_status, or None). Errors are strings naming
    the offending line; a duplicate live id is an error."""
    conf = cfg.get("aims") or {}
    if not conf.get("file") or not conf.get("heading"):
        return [], []
    rel = conf["file"]
    text = core.read(kb, rel) if text is None else text
    m = re.search(r"(?ms)^##\s+" + re.escape(conf["heading"]) + r"\s*$(.*?)(?=^## |\Z)", text)
    if not m:
        return [], [f"{rel} aims: section '## {conf['heading']}' not found"]
    aims, errors, live = [], [], set()
    for line in m.group(1).splitlines():
        if not line.startswith("- "):
            continue
        lm = AIM_LINE.match(line.rstrip())
        if not lm:
            errors.append(f"{rel} aims: line does not parse: {line[:70]!r}")
            continue
        try:
            datetime.date.fromisoformat(lm.group("date"))
            datetime.date.fromisoformat(lm.group("reviewed"))
        except ValueError:
            errors.append(f"{rel} aims: {lm.group('id')} has a bad date")
            continue
        carrier, carrier_status = None, None
        if lm.group("carrier") != "none":
            tgt = re.search(r"\(([^)\s]+)\)", lm.group("carrier")).group(1)
            carrier = os.path.normpath(os.path.join(os.path.dirname(rel), tgt)).replace(os.sep, "/")
            cfm = core.fm_block(core.read(kb, carrier))
            if core.frontmatter_value(cfm, "type") != "initiative":
                errors.append(f"{rel} aims: {lm.group('id')} carrier {carrier} is not an initiative page")
            carrier_status = core.frontmatter_value(cfm, "assignment_status")
        superseded = bool(lm.group("superseded"))
        if not superseded:
            if lm.group("id") in live:
                errors.append(f"{rel} aims: {lm.group('id')} appears twice without 'superseded'")
            live.add(lm.group("id"))
        aims.append({"id": lm.group("id"), "date": lm.group("date"), "text": lm.group("text"),
                     "carrier": carrier, "reviewed": lm.group("reviewed"),
                     "superseded": superseded, "carrier_status": carrier_status})
    return aims, errors
