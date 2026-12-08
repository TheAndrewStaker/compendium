#!/usr/bin/env python3
"""SessionStart hook body: inject the wiki's current focus + health into the session context.

session-status.sh checks that a wiki exists (staying silent and Python-free otherwise), reads
the hook payload, and runs this once. Every helper script (vendor-check, stale-source, the
extension runner) runs in this interpreter, so session start costs one interpreter start, not
seven (~150 ms each on Windows).

  - pulls (rebase, autostash) if an upstream is configured, bounded so a stalled remote can't
    hang session start, so a second machine starts current
  - surfaces wiki-health problems (failed auto-commit/push, missing lint gate, engine drift)
  - maintenance nudges, source re-checks, the lint-history delta
  - enabled extensions' session-context phase (hooks/ext.py), e.g. a work board
  - young-wiki hint (capture, don't query); the post-compaction capture pointer
  - sources org/personal drop-ins from $KB/status.d/*.sh
  - when wiki.config.json sets context_blocks, shows only the extension steps and drop-ins
    given a ceiling there (wikilib.context_providers names them), one warning line per other

Usage: session-status.py WIKI_ROOT HOOKS_DIR < hook-payload      Always exits 0.
Prints the hook's JSON: additionalContext and, when something needs the user, systemMessage.
Both are held to context_max_chars (wiki.config.json): the context is kept as blocks, and over
the cap whole blocks are dropped from the lowest priority up (wiki root line, compaction note,
other core notes, extension steps in order, status.d drop-ins in filename order), each named
with a way to see it (wikilib.fit_context).

       session-status.py --measure [WIKI_ROOT [HOOKS_DIR]]
Lint: one line per block with its chars and state, then the total against the cap; exit 1 when
anything is dropped or cut. No pull, no payload. WIKI_ROOT defaults as the hook's does.

       session-status.py --block ID --repo NAME [-- WIKI_ROOT HOOKS_DIR]
A cut block's pointer (wiki.config.json sets context_blocks): runs only provider ID for
repository NAME (empty when the session started outside a checkout) and prints its whole
output. No pull; the payload is empty, so a provider that renders from the hook payload is
recomputed without it. "--" ends the flags: the hook passes its paths after it.
"""
import datetime
import glob
import json
import os
import re
import shlex
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MEASURE = "--measure" in sys.argv[1:]
_args, BLOCK, REPO = [], None, None
_it = iter(sys.argv[1:])
for _a in _it:
    if _a == "--":                  # everything after is positional, whatever it is spelled
        _args += list(_it)
    elif _a == "--block":
        BLOCK = next(_it, "")
    elif _a == "--repo":
        REPO = next(_it, "")
    elif _a != "--measure":
        _args.append(_a)
QUIET = MEASURE or BLOCK is not None     # no pull, no payload, no harness translation
KB = _args[0] if _args else os.path.expanduser(os.environ.get("CLAUDE_PLUGIN_OPTION_WIKI_ROOT")
                                               or os.environ.get("WIKI_ROOT") or "~/wiki")
H = _args[1] if len(_args) > 1 else HERE  # H as the shell spelled it (quoted back to the agent)
sys.path.insert(0, HERE)
import wikilib  # noqa: E402  (also pins UTF-8 on the real standard streams)

PY = H + "/wiki-python.sh"
BASH = os.environ.get("WIKI_BASH") or "bash"


def git(*args, cwd=None):
    """(exit code, stdout without trailing newlines) of a git call against the wiki."""
    r = subprocess.run(["git", "-C", KB, *args] if cwd is None else ["git", *args],
                       capture_output=True, text=True, encoding="utf-8", errors="replace",
                       cwd=cwd)
    return r.returncode, r.stdout.rstrip("\n")


def run(script, *args, stdin=""):
    return wikilib.run_inprocess(os.path.join(HERE, script), *args, stdin=stdin)[0]


def kill_tree(p):
    """Stop a process and its children (git's transport helper outlives git). POSIX: SIGTERM
    to the group first, so git can remove its lock files, then SIGKILL. Never blocks for long."""
    if os.name == "nt":
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], capture_output=True)
    else:
        import signal
        try:
            os.killpg(p.pid, signal.SIGTERM)
            try:
                p.wait(timeout=1)
                return
            except subprocess.TimeoutExpired:
                os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
    try:
        p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        p.kill()
        try:
            p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass


def other_spelling(path):
    """The same Windows path in the other form Git Bash users write: C:/x <-> /c/x."""
    m = re.match(r"^([A-Za-z]):[/\\]", path)
    if m:
        return "/" + m.group(1).lower() + "/" + path[3:].replace(chr(92), "/")
    m = re.match(r"^/([a-z])/", path)
    return m.group(1).upper() + ":/" + path[3:] if m else path


warns = []
# The context as blocks, in output order: {"name", "text", "prio" (lower is kept longer), "how"}.
PRIO_ROOT, PRIO_RECOVER, PRIO_HEALTH, PRIO_YOUNG, PRIO_EXT, PRIO_DROPIN = 0, 1, 2, 3, 10, 100000
blocks = [{"name": "wiki root line", "text": f"(wiki root: {KB})\n\n", "prio": PRIO_ROOT,
           "how": KB}]


def session_repo():
    """The session's repository name: the main repository's even inside a linked worktree (the
    common git dir's parent), or '' outside one."""
    rc, common = git("rev-parse", "--git-common-dir", cwd=os.getcwd())
    if rc != 0 or not common:
        return ""
    common = common if os.path.isabs(common) else os.path.join(os.getcwd(), common)
    top = os.path.join(common, "..")
    return os.path.basename(os.path.realpath(top)) if os.path.isdir(top) else ""


def add(name, text, prio, how, **extra):
    blocks.append({"name": name, "text": text, "prio": prio, "how": how, **extra})


def main():
    global REPO
    hook_input = "" if QUIET else sys.stdin.buffer.read().decode("utf-8", "replace")
    gitdir = git("rev-parse", "--absolute-git-dir")[1]

    # 0. Sync down first, BOUNDED: never let a stalled remote block session start. Only attempted
    #    when origin + an upstream are configured. Past PULL_TIMEOUT seconds the attempt is killed,
    #    so it cannot mutate the checkout after session context was captured. Override the wait via
    #    $WIKI_PULL_TIMEOUT (tests only).
    if not QUIET and git("remote", "get-url", "origin")[0] == 0 \
            and git("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}")[0] == 0:
        try:
            timeout = int(os.environ.get("WIKI_PULL_TIMEOUT") or 5)
        except ValueError:
            timeout = 5
        p = subprocess.Popen(["git", "-C", KB, "pull", "--rebase", "--autostash", "-q"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=(os.name != "nt"))
        try:
            if p.wait(timeout=timeout) != 0:
                warns.append(f"wiki pull --rebase failed (diverged?) -- resolve in {KB} before it drifts")
        except subprocess.TimeoutExpired:
            # The whole tree: git's transport helper (ssh, a credential prompt) outlives git itself.
            kill_tree(p)
            warns.append(f"wiki pull --rebase exceeded {timeout}s (slow/stalled remote) -- "
                         f"terminated; retry manually")


    def read_text(path):
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                return fh.read()
        except OSError:
            return None


    # 1. Health: a failed auto-commit/push or a missing lint gate must not stay silent.
    failed = read_text(os.path.join(KB, ".auto-commit-failed"))
    if failed is not None:
        warns.append(f"wiki auto-commit is FAILING (see {KB}/.auto-commit-failed); the agent has the "
                     f"details and should fix it")
        body = "\n".join("  " + ln for ln in failed.rstrip("\n").split("\n")) if failed.strip("\n") \
            else ""
        add("auto-commit failure", "Wiki changes are NOT being committed: they fail the wiki's "
            "commit gate. Fix these first (or tell the user what is needed), then the next turn "
            f"commits them:\n{body}\n\n", PRIO_HEALTH, f"{KB}/.auto-commit-failed",
            failure=failed)
    if os.path.isfile(os.path.join(KB, ".push-failed")):
        warns.append(f"wiki push is FAILING (see {KB}/.push-failed) -- commits are local-only")
    # Vendored engine against the plugin: a plugin change this wiki lacks, or a local edit not yet upstream.
    if os.path.isfile(os.path.join(KB, "hooks", "VENDOR.manifest")):
        os.environ.setdefault("CLAUDE_PLUGIN_ROOT", H.rsplit("/", 1)[0])
        vsum = run("vendor-check.py", KB).split("\n")
        behind = [ln for ln in vsum if ln.startswith("  VENDOR-BEHIND")]
        ahead = [ln for ln in vsum if ln.startswith("  VENDOR-AHEAD")]
        if behind:
            refresh = "\n".join(ln[len("  refresh: "):] for ln in vsum if ln.startswith("  refresh: "))
            warns.append(f"wiki engine is {len(behind)} file(s) behind the plugin -- refresh: {refresh}")
        if ahead:
            names = "".join(re.match(r"  VENDOR-AHEAD ([^ ]*)", ln).group(1) + " " for ln in ahead)
            warns.append(f"wiki engine has {len(ahead)} local edit(s) not in the plugin -- upstream "
                         f"them: {names}")
    hp = git("config", "core.hooksPath")[1]
    if not hp or os.path.realpath(os.path.join(KB, os.path.expanduser(hp))) \
            != os.path.realpath(os.path.join(KB, "hooks")):
        warns.append(f"wiki lint gate not installed -- run: git -C {KB} config core.hooksPath hooks")
    # Contract check: a wiki no user instruction file points at is inert (no session knows to consult
    # it). Warn if the always-loaded user CLAUDE.md doesn't reference the wiki (its root path,
    # KNOWLEDGE.md, AGENTS.md import, or wiki-query). The guard behind wiki-setup's contract wiring.
    claude_md = (os.environ.get("CLAUDE_CONFIG_DIR")
                 or os.path.join(os.environ.get("HOME") or os.path.expanduser("~"), ".claude")) \
        + "/CLAUDE.md"
    text = read_text(claude_md)
    if text is not None and not any(n.lower() in text.lower()
                                    for n in ("KNOWLEDGE.md", "wiki-query", KB,
                                              other_spelling(KB))):
        warns.append(f"wiki exists but {claude_md} doesn't point at it -- run the wiki-setup skill to "
                     f"wire the AGENTS.md contract, or sessions won't consult the wiki")

    cfg = wikilib.load_config(KB)
    # A wiki that sets context_blocks shows only providers given a ceiling there; the commit
    # gate refuses a tracked one without, so a miss here is a local change. One line each.
    alloc, bad = wikilib.context_ceilings(cfg)
    warns.extend(bad)
    if alloc is None and wikilib.config_sets(KB, "context_blocks"):
        warns.append("context_blocks in wiki.config.json is not a map of provider ID to "
                      "ceiling; ignored")

    def unallocated(pid):
        if pid in alloc:
            return False
        warns.append(f"{pid} has no ceiling in context_blocks; not shown")
        return True

    # 1a2. The agent contract: a wiki older than it, or one whose AGENTS.md lacks rules the
    # current template carries, never receives contract changes on its own (the file is the
    # owner's). Two small reads.
    gaps = wikilib.contract_gaps(KB)
    if gaps == ["(no AGENTS.md)"]:
        warns.append("contract: this wiki has no AGENTS.md (the agent contract) -- re-run the "
                     "wiki-setup skill; it adds what is missing and keeps everything else")
    elif gaps:
        warns.append(f"contract: AGENTS.md lacks {len(gaps)} rule(s) of the current contract "
                     f"({'; '.join(gaps[:3])}) -- re-run the wiki-setup skill to add them")

    # 1b. Maintenance nudge: an unrun-mechanism detector. Off unless reflect_nudge_days > 0.
    raw = cfg.get("reflect_nudge_days", 0)
    raw = str(raw)      # null shows as 'None', as the shell version reported it
    nudge_days = 0
    if raw and not re.fullmatch(r"[0-9]+", raw):
        warns.append(f"maintenance: reflect_nudge_days is not a whole number ('{raw}'), ignoring")
    elif raw:
        nudge_days = int(raw)
    if nudge_days > 0:
        found = sorted(glob.glob(os.path.join(KB, "analyses", "reflection-*.md")))
        if not found:
            warns.append(f"maintenance: reflect has never run (cap {nudge_days}d)")
        else:
            m = re.match(r"^reflection-([0-9-]*)\.md$", os.path.basename(found[-1]))
            try:
                age = (datetime.date.today() - datetime.date.fromisoformat(m.group(1) if m else "")).days
            except ValueError:
                age = None
            if age is not None and age > nudge_days:
                warns.append(f"maintenance: reflect last ran {age}d ago (cap {nudge_days}d)")

    # 1b0. Reflect nudge by change, not by the clock: N content pages changed since the newest
    # reflection log (or ever, when reflect has never run). Default 20; 0 turns it off.
    try:
        nudge_pages = int(cfg.get("reflect_nudge_pages", 20) or 0)
    except (TypeError, ValueError):
        nudge_pages = 0
    if nudge_pages > 0 and gitdir:
        logs = sorted(glob.glob(os.path.join(KB, "analyses", "reflection-*.md")))
        m = re.match(r"^reflection-(\d{4}-\d{2}-\d{2})", os.path.basename(logs[-1])) if logs else None
        dirs = [d.rstrip("/") for d in cfg.get("content_dirs") or []]
        # Never run: every tracked page counts, and listing them is far cheaper than a history walk.
        cmd = (["log", "--since", m.group(1) + "T23:59:59", "--name-only", "--format="] if m
               else ["ls-files"])
        r = subprocess.run(["git", "-C", KB, *cmd, "--", *dirs],
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        changed = {p for p in r.stdout.splitlines()
                   if p.endswith(".md") and os.path.basename(p) != "index.md"}
        if len(changed) >= nudge_pages:
            what = (f"{len(changed)} pages changed since reflect last ran ({m.group(1)})" if m
                    else f"reflect has never run over these {len(changed)} pages")
            warns.append(f"maintenance: {what}; the reflect skill re-checks the longest-unchecked "
                         "ones and records what still holds")

    # 1b1. Source re-checks: pages citing a source that changed after the page was last verified.
    # Cursor-free (stale-source.py --due), so a flag clears only when the page records reviewed:.
    if os.path.isfile(os.path.join(HERE, "stale-source.py")) and gitdir:
        due = sorted({m.group(1) for m in re.finditer(r"(?m)^  RE-CHECK ([^ ]*) ",
                                                      run("stale-source.py", "--due", KB))})
        if due:
            warns.append(f"sources: {len(due)} page(s) cite a source changed since they were verified "
                         f"({', '.join(due[:3])}); reflect re-checks them")

    # 1c. Lint-history delta: which advisory counters changed between the last two lint runs.
    hist = os.path.join(gitdir, "compendium", "lint-history.tsv") if gitdir else ""
    if not (hist and os.path.isfile(hist)):
        hist = os.path.join(KB, ".compendium", "lint-history.tsv")
    rows = [ln for ln in (read_text(hist) or "").split("\n") if ln.strip()]
    if len(rows) >= 2:
        def parse(line):
            parts = line.split("\t", 1)
            return dict(re.findall(r"([\w-]+):(\?|\d+)", parts[1])) if len(parts) == 2 else {}
        prev, cur = parse(rows[-2]), parse(rows[-1])
        changed = [f"{k} {prev[k]}->{v}" + (" (checker failed)" if v == "?" else "")
                   for k, v in cur.items() if k in prev and prev[k] != v]
        if changed:
            warns.append("advisories since last lint: " + ", ".join(changed))

    # 2. Extensions' session context (hooks/ext.py, phase session-context), e.g. a work board. They
    # read what is on disk; pre-commit regenerates generated files, so session start stays read-only.
    # They get the session's repo name (the main repository's name even inside a linked worktree:
    # the common git dir's parent) and the hook payload. Nothing enabled: nothing runs, no git call.
    # An opted-in wiki also needs it for its event record, extensions or not.
    import ext
    found = ext.discover(KB, wikilib.load_config(KB))
    if (found or alloc is not None) and REPO is None:
        REPO = session_repo()
    if found:
        repo = REPO
        try:
            res = json.loads(run("ext.py", "run", "session-context", KB, "--repo", repo,
                                 stdin=hook_input) or "null")
        except ValueError:
            res = None
        if isinstance(res, dict):
            steps = [st for st in res.get("steps") or []
                     if isinstance(st, dict) and st.get("context")]
            # With context_blocks set, ext.py already ran only steps with a ceiling.
            if alloc is None and not steps and res.get("context"):
                steps = [{"name": "extension context",
                          "command": f"python3 {HERE}/ext.py run session-context {KB}",
                          "context": str(res["context"])}]
            texts = wikilib.edge_strip(wikilib.step_texts([str(st["context"]) for st in steps]),
                                       tail="\n", suffix="\n\n")
            for n, (st, t) in enumerate(zip(steps, texts)):
                if t:
                    extra = {"pid": f"ext:{st['ext']}:{st['id']}"} if alloc is not None else {}
                    add(f"extension step {st['name']}", t, PRIO_EXT + n,
                        st.get("command", ""), **extra)
            ext_warn = str(res.get("warn") or "").rstrip("\n")
            if ext_warn:
                warns.append(ext_warn)

    # 3. Young-wiki hint: below the configured threshold, bias toward capture over query.
    dirs = cfg.get("content_dirs") or []
    if dirs:
        specs = [d.rstrip("/") + "/*.md" for d in dirs]
        rc, out = git("-c", "core.quotePath=false", "ls-files", *specs)
        pages = len(out.split("\n")) if out else 0
        try:
            threshold = int(cfg.get("young_wiki_pages"))
        except (TypeError, ValueError):
            threshold = None
        if threshold is not None and pages < threshold:
            add("young-wiki hint", f"(Wiki is young ({pages} content pages): capture findings as "
                f"pages; don't expect query to retrieve much yet.)\n\n", PRIO_YOUNG,
                "young_wiki_pages in wiki.config.json")


    # 3b. Chat-only capture: after a compaction or a /clear, what the user asked for in the earlier
    #     context survives only in its transcript. Point the agent at it once, at the loss point.
    def ran_clear(f):
        try:
            with open(f, "rb") as fh:
                fh.seek(0, 2)
                start = max(0, fh.tell() - 65536)
                fh.seek(start)
                tail = fh.read().decode("utf-8", "ignore").splitlines()[1 if start else 0:]
        except OSError:
            return False
        for line in reversed(tail):
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("type") != "user":
                continue
            c = (e.get("message") or {}).get("content")
            return isinstance(c, str) and "<command-name>/clear</command-name>" in c
        return False


    def capture_source(payload):
        try:
            d = json.loads(payload)
            src, tp = d.get("source"), d.get("transcript_path") or ""
            if src not in ("compact", "clear") or not tp:
                return ""
            prev = tp
            if src == "clear":
                d = os.path.dirname(tp)
                # Keep the separator the payload used: on Windows, os.path.join would print C:/x\old.jsonl.
                sib = (lambda f: d + tp[len(d)] + os.path.basename(f)) if d else (lambda f: f)
                others = sorted((sib(f) for f in glob.glob(os.path.join(d, "*.jsonl"))
                                 if os.path.abspath(f) != os.path.abspath(tp)),
                                key=os.path.getmtime, reverse=True)
                prev = next((f for f in others[:20] if ran_clear(f)), "")
            return prev if prev and os.path.isfile(prev) else ""
        except Exception:  # noqa: BLE001  (a malformed payload means no pointer, never a failure)
            return ""


    if hook_input:
        capture = capture_source(hook_input)
        if capture:
            add("compaction note", f"(Context was just compacted or cleared. Before other work, list the user's own "
                    f"turns with `bash \"{PY}\" \"{H}/user-turns.py\" \"{capture}\"` and file anything "
                    f"they asked for, committed to, or said they want to do that is not yet in the "
                    f"wiki, where this wiki's conventions say it belongs. Skip what is already filed; "
                    f"file nothing that is only chatter.)\n\n", PRIO_RECOVER,
                f"bash \"{PY}\" \"{H}/user-turns.py\" \"{capture}\"")

    # 4. Org/personal drop-ins (e.g. an assignment injector). Each prints raw context to stdout.
    for n, s in enumerate(sorted(glob.glob(os.path.join(KB, "status.d", "*.sh")))):
        if not os.path.isfile(s):
            continue
        if alloc is not None and (not wikilib.dropin_name_ok(os.path.basename(s))
                                  or unallocated("status.d/" + os.path.basename(s))):
            continue
        # The wrapper's own bash (WIKI_BASH): a bare "bash" on Windows can resolve to WSL's
        # System32\bash.exe, which cannot run a Git Bash script.
        try:
            r = subprocess.run([BASH, s], env={**os.environ, "WIKI_ROOT": KB},
                               capture_output=True, text=True, encoding="utf-8",
                               errors="replace", timeout=15)
        except subprocess.TimeoutExpired:
            warns.append(f"status.d drop-in {os.path.basename(s)} took over 15s -- skipped")
            continue
        out = r.stdout.rstrip("\n")
        if out:
            extra = {"pid": "status.d/" + os.path.basename(s)} if alloc is not None else {}
            add(f"status.d drop-in {os.path.basename(s)}", out + "\n\n", PRIO_DROPIN + n,
                s, **extra)


def recover_cmd(pid):
    """The command that prints one provider's whole output: every argument quoted, absolute
    paths, the session's repository always named (an empty one too)."""
    h = os.path.abspath(H)
    return " ".join(shlex.quote(a) for a in (
        "bash", os.path.join(h, "wiki-python.sh"), os.path.join(h, "session-status.py"),
        "--block", pid, "--repo", REPO or "", "--", os.path.abspath(KB), h))


def recover():
    """--block ID: run only that provider, uncut, for --repo's repository, with no payload."""
    alloc, _ = wikilib.context_ceilings(wikilib.load_config(KB))
    if not alloc or BLOCK not in alloc:
        print(f"no session-context provider {BLOCK} with a ceiling in context_blocks",
              file=sys.stderr)
        return 1
    if BLOCK.startswith("ext:"):
        import ext
        _, name, sid = BLOCK.split(":", 2)
        rc, text, err = ext.run_one(KB, name, sid, REPO or "")
    else:
        path = os.path.join(KB, *BLOCK.split("/"))
        if not (BLOCK.startswith("status.d/") and os.path.isfile(path)):
            print(f"no drop-in {BLOCK}", file=sys.stderr)
            return 1
        r = subprocess.run([BASH, path], env={**os.environ, "WIKI_ROOT": KB},
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        rc, text, err = (0, r.stdout, None) if r.returncode == 0 else \
            (2, r.stdout, f"{BLOCK} exited {r.returncode}: {r.stderr.strip()}")
    # Session start shows a provider's output whatever its exit status, so the pointer returns
    # it too; a failure is reported beside it.
    if err:
        print(err, file=sys.stderr)
    if text.strip():
        print(text.rstrip("\n"))
        return 0
    return rc


def hold_blocks(alloc):
    """With context_blocks set: each provider's block is held to its ceiling (cut at a line,
    with a pointer to its whole output charged against the ceiling), and core's failure excerpt
    is shortened to the core reserve (it points to its log). Returns the IDs of blocks whose
    pointer did not fit their ceiling, so they left the context."""
    for b in blocks:
        pid = b.get("pid")
        if pid:
            b["raw"], b["cmd"], b["ceiling"] = b["text"], recover_cmd(pid), alloc[pid]
            b["text"], b["held"] = wikilib.hold_to_ceiling(b["raw"], b["ceiling"], b["cmd"])
    failure = next((b for b in blocks if "failure" in b), None)
    if failure is not None:
        others = sum(len(b["text"]) for b in blocks if "pid" not in b and b is not failure)
        whole = failure["text"]
        room = wikilib.CONTEXT_CORE_RESERVE - others
        failure["text"], omitted = wikilib.failure_excerpt(
            whole.split(":\n", 1)[0] + ":\n", failure["failure"], f"{KB}/.auto-commit-failed", room,
            report=True)
        if omitted:   # recorded as a cut (record_events), not a hold
            failure["core_cut"] = (len(whole), max(0, room))
    return [b["pid"] for b in blocks if b.get("held") == "over"]


def shrink_providers(budget):
    """When core runs past its reserve (long paths) or a single-channel harness needs room,
    cut providers further, from the lowest priority up: first only those that can give up the
    excess and keep their pointer, then any, so a small block is not emptied while a large one
    could have absorbed the cut."""
    order = sorted((b for b in blocks if b.get("pid")), key=lambda b: -b["prio"])
    for strict in (True, False):
        for b in order:
            excess = sum(len(x["text"]) for x in blocks) - budget
            if excess <= 0:
                return
            if not b["text"]:
                continue
            text, held = wikilib.hold_to_ceiling(b["raw"], max(0, len(b["text"]) - excess),
                                                 b["cmd"])
            if strict and held == "over":
                continue
            b["text"], b["held"] = text, held


def required_lines(pids):
    by = {b.get("pid"): b for b in blocks}
    return [f"{p} is over its ceiling of {by[p]['ceiling']} chars; the whole block: {by[p]['cmd']}"
            for p in pids]


def record_events(fit):
    """This start, and each block it cut or left out, for the daily scan (wikilib)."""
    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    rows = [(ts, "start", "", 0, 0, 0, REPO or "")]
    for b, r in zip(blocks, fit["blocks"]):
        state = r["state"] if r["state"] != "kept" else b.get("held", "kept")
        raw, ceiling = len(b.get("raw", b["text"])), b.get("ceiling", 0)
        if b.get("core_cut"):
            raw, ceiling = b["core_cut"]
            state = "cut" if state == "kept" else state
        if state in ("cut", "over", "dropped"):
            pid = b.get("pid") or "core:" + re.sub(r"[^a-z0-9]+", "-", b["name"].lower()).strip("-")
            rows.append((ts, pid, {"over": "dropped"}.get(state, state), raw, ceiling,
                         0 if r["state"] == "dropped" else len(b["text"]), REPO or ""))
    wikilib.record_context_events(KB, rows)


def entry():
    if BLOCK is not None:           # a cut block's pointer: that provider alone, whole
        return recover()
    try:
        main()
    except Exception as e:  # noqa: BLE001  (whatever was collected still reaches the session)
        warns.append(f"session-status failed part-way ({type(e).__name__}: {e}); the rest of this "
                     f"report is missing")
    cfg = wikilib.load_config(KB)
    cap, cap_warn = wikilib.context_cap(cfg)
    alloc = wikilib.context_ceilings(cfg)[0]
    # Antigravity has one channel: its adapter joins context and warnings with a blank line.
    # A pointer to a block that left the context must reach it whole, so on that harness the
    # context makes room for it first (a compact index when the full commands are long).
    single = harness.ACTIVE == "antigravity"
    required, req_text, need = [], "", 0

    def pointers_text(over_ids):
        """The required pointer lines as one message, compact when the full commands are long."""
        text = "wiki: " + " | ".join(required_lines(over_ids))
        if len(text) <= cap // 3:
            return text
        short = " ".join(shlex.quote(a) for a in (
            "python3", os.path.join(os.path.abspath(H), "session-status.py"), "--block", "ID",
            "--repo", REPO or "", "--", os.path.abspath(KB)))
        return "wiki: " + wikilib.recovery_index(over_ids, [recover_cmd("ID"), short, None],
                                                 cap // 3 - 6)

    if alloc is not None:
        try:
            over_ids = hold_blocks(alloc)
            # Trimming can push another block out; its pointer is then counted and shown too.
            for _ in range(4):
                if single and over_ids:
                    req_text = pointers_text(over_ids)
                    need = len(req_text) + 2
                shrink_providers(cap - need)
                now = [b["pid"] for b in blocks if b.get("held") == "over"]
                if now == over_ids:
                    break
                over_ids = now
            required = required_lines(over_ids)
        except Exception as e:  # noqa: BLE001  (the whole-block fitter below still holds the cap)
            warns.append(f"session-status could not hold blocks to their ceilings "
                         f"({type(e).__name__}: {e})")
    ctx, fit = wikilib.fit_context(blocks, max(0, cap - need))
    over = wikilib.budget_warning("session context", fit)
    held = [b for b in blocks if b.get("held") in ("cut", "over")]
    if MEASURE:
        for b, r in zip(blocks, fit["blocks"]):
            st = b.get("held") if b.get("held") in ("cut", "over") and r["state"] == "kept" \
                else r["state"]
            st = {"over": "dropped"}.get(st, st)
            print(f"{len(b.get('raw', b['text'])):>7}  {st:<7}  {b['name']}")
        print(f"TOTAL {fit['total']} of {cap} chars"
              + (f"; dropped or cut: {', '.join(fit['dropped'] + fit['cut'])}" if over else "")
              + (f"; held to their ceilings: {', '.join(b['pid'] for b in held)}" if held else ""))
        if cap_warn:
            print(f"warning: {cap_warn}")
        return 1 if over or held else 0
    warns[:0] = [w for w in (over, cap_warn) if w]
    if alloc is not None:
        try:
            record_events(fit)
        except Exception:   # noqa: BLE001  (a record is never worth the session's context)
            pass
    result = {"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": ctx}}
    if single:
        # The required pointers whole, then whatever optional warnings fit after them.
        room = cap - len(ctx) - 2
        msg = req_text if req_text and len(req_text) <= room else ""
        rest = room - len(msg) - (3 if msg else 0)
        if warns and rest > 0:
            opt = ("" if msg else "wiki: ") + " | ".join(warns)
            if len(opt) > rest:      # truncated only when it must be, and only if that says something
                opt = wikilib.cap_message(opt, rest) if rest > 20 else ""
            if opt:
                msg = f"{msg} | {opt}" if msg else opt
        if msg:
            result["systemMessage"] = msg
    else:
        warns[:0] = required
        if warns:
            result["systemMessage"] = wikilib.cap_message("wiki: " + " | ".join(warns), cap)
    try:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    except UnicodeEncodeError:      # e.g. a lone surrogate in a payload path: escape, never drop
        print(json.dumps(result, ensure_ascii=True, indent=2))
    return 0


# harness.run translates Antigravity's payload and output; Claude Code and Codex pass straight through.
import harness  # noqa: E402
sys.exit(entry() if QUIET else harness.run(entry, "SessionStart"))
