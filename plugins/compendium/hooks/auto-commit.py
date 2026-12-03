#!/usr/bin/env python3
"""Stop / SessionEnd hook body: auto-commit the wiki whenever it has uncommitted changes, so
ending or force-terminating a session never loses agent-authored findings. auto-commit.sh is a
thin launcher for this file; everything runs in one interpreter (on Windows each interpreter
start costs ~60-150 ms, and the bash version started seven).

Contract (tests/sections/13, 20, 23, 24, 27, 28, 37, 42):
- Codex payloads (turn_id or model) and CODEX_THREAD_ID: exit 0, touch nothing.
- auto_commit false: no commit. A live lock (another Stop/SessionEnd): no-op.
- The commit is judged on a private index, so another session's staging is never committed
  or unstaged. Gate failures that name a page are attributed: the session whose transcript
  wrote a failing page gets exit 2 once with the failing lines (fix them in the same turn);
  any other session commits everything except the failing pages and exits 0, with a
  .auto-commit-failed breadcrumb for session start.
- Extension stop steps (hooks/ext.py) report once per stop chain, after the commit: Stop
  additionalContext on a clean exit, or appended to an exit-2 block.
- auto_push: push only when HEAD is ahead of its upstream; failure is a breadcrumb only.
- SessionEnd runs under a short harness budget (1.5 s by default; a plugin's timeout does not
  raise it). It logs start/end to <git-dir>/compendium/session-end.log, and when the tree is
  dirty it hands the commit to a detached worker and returns.
"""
import io
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wikilib  # noqa: E402  (sets core.safecrlf/core.quotePath for every git started here)

LOCK_STALE_SECONDS = 120    # far beyond any hook timeout; an older lock is a crashed run's
LOG_LINES = 500
CORE_CODES = ("BROKEN LINK", "UNRESOLVED", "BADYAML", "PORT-DUPKEY", "PORT-TAB", "PORT-HASH",
              "PORT-STATUS", "UNKNOWN-TYPE", "UNCHECKABLE-ADDED", "ORPHAN", "UNINDEXED",
              "DEADEND", "MISSED-LINK-ADDED", "IGNORED-TARGET", "LARGE-FILE", "WIKILINK",
              "NO-TYPE")
FIX_HINT = ("Fix them now: frontmatter with wiki-fm set <page> <field>=<value> (it validates\n"
            "before writing); a missing index line, link or target by editing the page named.")


def git(*args, env=None):
    r = subprocess.run(["git", *args], capture_output=True, text=True, encoding="utf-8",
                       errors="replace", env=env)
    return r.returncode, r.stdout.rstrip("\n"), r.stderr


def run_script(path, *args, stdin="", env=None):
    """A core Python script in this interpreter: (stdout, stderr, rc). env, if given, is laid
    over os.environ for the call and restored after."""
    saved = None
    if env:
        saved = dict(os.environ)
        os.environ.update(env)
    try:
        return wikilib.run_inprocess(path, *args, stdin=stdin)
    finally:
        wikilib._CACHE = None       # lint enables the memo; a writer must not keep it
        if saved is not None:
            os.environ.clear()
            os.environ.update(saved)


def ext(*args, stdin=""):
    path = os.path.join(HERE, "ext.py")
    if not os.path.isfile(path):
        return ""
    return run_script(path, *args, stdin=stdin)[0]


def now():
    return time.strftime("%Y-%m-%d %H:%M:%S")


def append_trimmed(path, text):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "a", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
        with open(path, encoding="utf-8", errors="replace") as fh:
            lines = fh.readlines()
        if len(lines) > LOG_LINES:
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.writelines(lines[-LOG_LINES:])
    except OSError:
        pass


def remove(path):
    try:
        os.remove(path)
    except OSError:
        pass


# ---------------------------------------------------------------- lock
def pid_alive(pid):
    """POSIX only: signal 0 probes without delivering. On Windows os.kill(pid, 0) would
    terminate the process, and a bash-written pid is an MSYS pid, so there the lock's age
    alone decides."""
    if os.name == "nt":
        return True
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except (PermissionError, OSError):
        return True
    return True


def take_lock(lock):
    """True when this run holds the lock. A live holder makes this run a no-op; a stale one
    (dead pid, or older than LOCK_STALE_SECONDS) is taken over."""
    for _ in range(2):
        try:
            os.mkdir(lock)
            with open(os.path.join(lock, "pid"), "w", encoding="utf-8") as fh:
                fh.write(f"{os.getpid()}\n")
            return True
        except FileExistsError:
            pidf = os.path.join(lock, "pid")
            try:
                age = time.time() - os.path.getmtime(pidf if os.path.exists(pidf) else lock)
                pid = int(open(pidf, encoding="utf-8").read().strip() or 0)
            except (OSError, ValueError):
                age, pid = LOCK_STALE_SECONDS + 1, 0
            if age < LOCK_STALE_SECONDS and pid and pid_alive(pid):
                return False
            remove(pidf)
            try:
                os.rmdir(lock)
            except OSError:
                return False
        except OSError:
            return False
    return False


def release_lock(lock):
    remove(os.path.join(lock, "pid"))
    try:
        os.rmdir(lock)
    except OSError:
        pass


# ---------------------------------------------------------------- gate
def gate_re(kb):
    codes = list(CORE_CODES) + ext("gate-codes", kb).split()
    alt = "|".join(re.escape(c) for c in dict.fromkeys(codes))
    return re.compile(r"^\s*(?:" + alt + r") ")


def gate_pages(lines):
    out = []
    for line in lines:
        m = re.match(r"^\s*(?:BROKEN LINK|[A-Z-]+) (\S+)", line)
        if m and m.group(1) not in out:
            out.append(m.group(1))
    return sorted(out)


def touched(transcript, kb, files):
    """Which of files this session wrote, judged from its transcript."""
    if not files or not transcript or not os.path.isfile(transcript):
        return []
    out = run_script(os.path.join(HERE, "session-touched.py"), transcript, kb, *files)[0]
    return [l for l in out.splitlines() if l]


class Run:
    def __init__(self, kb, gd, event, transcript):
        self.kb, self.gd, self.event, self.transcript = kb, gd, event, transcript
        self.held, self.mine, self.fails = [], [], []

    def log_event(self, what, detail):
        body = "".join(f"\t{l}\n" for l in detail.splitlines()) or "\t\n"
        append_trimmed(os.path.join(self.gd, "compendium", "auto-commit.log"),
                       f"{now()}\t{self.event}\t{os.path.basename(self.transcript)}\t{what}\n{body}")

    def block_writer(self, lines, mine, guard_msg):
        """Exit 2 for the session that wrote a failing page: its lines and how to fix them."""
        self.log_event("writer blocked by the commit gate", "\n".join(lines))
        msg = ["wiki: pages this session wrote fail the commit gate, so nothing was committed:"]
        msg += ["  " + l.strip() for l in lines if any(p in l for p in mine)]
        msg.append(FIX_HINT)
        if guard_msg:
            msg.append(guard_msg)
        sys.stderr.write("\n".join(msg) + "\n")
        return 2

    def commit(self, lint_h, gre, can_block, guard_msg):
        """The dirty-tree path. Returns an exit code to stop with, or None to carry on."""
        kb, failed = self.kb, os.path.join(self.kb, ".auto-commit-failed")
        fd, view = tempfile.mkstemp(prefix="wiki-auto-index.")
        os.close(fd)
        os.unlink(view)
        ienv = dict(os.environ, GIT_INDEX_FILE=view)
        try:
            git("read-tree", "HEAD", env=ienv)
            git("add", "-A", env=ienv)
            lint_args = {"GIT_INDEX_FILE": view, "WIKI_CHECK_INDEX": "1", "WIKI_LINT_GATE_ONLY": "1"}
            if lint_h == HERE:
                out = run_script(os.path.join(HERE, "lint.py"), kb, env=lint_args)[0]
            else:   # a legacy wiki engine judges its own gates
                out = subprocess.run(["bash", os.path.join(lint_h, "lint.sh"), kb],
                                     capture_output=True, text=True, encoding="utf-8",
                                     errors="replace", env=dict(os.environ, **lint_args)).stdout
            fails = [l for l in out.splitlines() if gre.match(l)]
            if fails:
                files = gate_pages(fails)
                self.mine = touched(self.transcript, kb, files)
                if self.mine and can_block:
                    return self.block_writer(fails, self.mine, guard_msg)
                self.held, self.fails = files, fails
                self.log_event("held back by the commit gate", "\n".join(fails))
            _, changed, _ = git("diff", "--cached", "--name-only", "-z", "--no-renames", "HEAD",
                                env=ienv)
        finally:
            remove(view)
            remove(view + ".lock")
        paths = [p for p in changed.split("\0") if p and p not in self.held]
        # A dirty tree can stage to nothing: another committer took the same changes, or the
        # difference was stat-only. Not a failure.
        if not paths:
            remove(failed)
            return None
        # The commit re-reads the tree, which another session may have changed since the check
        # above. A page the commit gate then names is held back like any other, and the rest
        # commits; only a failure that names no committed page is reported as one.
        msg = f"session auto-save: wiki findings ({time.strftime('%Y-%m-%d')})"
        cenv = {"WIKI_LINT_GATE_ONLY": "1", "WIKI_LINT_HOOKS": lint_h}
        wc = os.path.join(HERE, "..", "bin", "wiki-commit")
        committed, out = False, ""
        for _ in range(4):
            if not paths:
                break
            o, e, rc = run_script(wc, "--root", kb, "-m", msg, "--", *paths, env=cenv)
            out = (o + e).strip()
            if rc == 0:
                committed = True
                break
            late = [l for l in out.splitlines() if gre.match(l)]
            bad = [p for p in gate_pages(late) if p in paths]
            if not bad:
                break
            late_mine = touched(self.transcript, kb, bad)
            if late_mine and can_block:
                return self.block_writer(late, late_mine, guard_msg)
            self.mine = sorted(set(self.mine) | set(late_mine))
            self.log_event("held back by the commit gate", "\n".join(late))
            self.held = sorted(set(self.held) | set(bad))
            self.fails += late
            paths = [p for p in paths if p not in bad]
        if committed or not paths:
            remove(failed)
            return None
        self.log_event("commit failed", out)
        with open(failed, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(f"auto-commit failed {time.strftime('%Y-%m-%d %H:%M')} -- commit aborted, "
                     f"changes remain uncommitted\n{out}\n")
        sys.stderr.write(f"wiki auto-commit FAILED -- see {failed}; run the wiki lint\n")
        return 1


def finish(rc, guard_msg, warn, block):
    """The extensions' messages come after whatever was committed."""
    if block:
        sys.stderr.write((guard_msg + "\n" if guard_msg else "") + block + "\n")
        return 2
    if guard_msg or warn:
        if rc == 0:
            out = {}
            if guard_msg:
                out["hookSpecificOutput"] = {"hookEventName": "Stop", "additionalContext": guard_msg}
            if warn:
                out["systemMessage"] = "wiki: " + warn
            print(json.dumps(out))
            return 0
        if guard_msg:
            sys.stderr.write(guard_msg + "\n")
            return 2
    return rc


def push(kb, dirty_before, ahead_before, upstream):
    if not upstream or (not dirty_before and ahead_before == 0):
        return
    if git("remote", "get-url", "origin")[0] != 0:
        return
    rc, _, err = git("push", "-q")
    pf = os.path.join(kb, ".push-failed")
    if rc:
        with open(pf, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(f"wiki push failed {time.strftime('%Y-%m-%d %H:%M')} -- commit is "
                     f"local-only; pull/resolve then push\n{err}")
    else:
        remove(pf)


def status(kb):
    """(dirty, upstream configured, commits ahead) from one git call."""
    _, out, _ = git("--no-optional-locks", "status", "--porcelain=v2", "--branch",
                    "--untracked-files=all")
    dirty = upstream = False
    ahead = 0
    for line in out.splitlines():
        if line.startswith("# branch.upstream "):
            upstream = True
        elif line.startswith("# branch.ab "):
            try:
                ahead = int(line.split()[2].lstrip("+"))
            except (IndexError, ValueError):
                ahead = 1
        elif line and not line.startswith("#"):
            dirty = True
    return dirty, upstream, ahead


def hand_off(raw):
    """SessionEnd with a dirty tree: a detached worker commits, so the hook returns inside the
    harness's budget. The next Stop is the safety net if the worker is cut off."""
    env = dict(os.environ, WIKI_AUTOCOMMIT_WORKER="1")
    kw = {}
    if os.name == "nt":
        # CREATE_NO_WINDOW, not DETACHED_PROCESS (measured 3x slower); breakaway from the
        # harness's job object when allowed, so closing the session does not end the worker.
        base = subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP
        flags = [base | 0x01000000, base]   # CREATE_BREAKAWAY_FROM_JOB
    else:
        kw["start_new_session"] = True
        flags = [0]
    for f in flags:
        try:
            p = subprocess.Popen([sys.executable, os.path.abspath(__file__)], env=env,
                                 stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, close_fds=True, creationflags=f, **kw)
            p.stdin.write(raw.encode("utf-8"))
            p.stdin.close()
            return True
        except OSError:
            continue
    return False


def main():
    raw = sys.stdin.read() if not sys.stdin.isatty() else ""
    # Codex runs this same hook file, but its edits to the wiki are not this hook's to commit,
    # and a non-zero exit there shows as "Stop Failed" on every turn. A Codex payload carries a
    # turn_id and a model; Claude Code's Stop and SessionEnd payloads carry neither.
    if '"turn_id"' in raw or '"model"' in raw or os.environ.get("CODEX_THREAD_ID"):
        return 0
    try:
        payload = json.loads(raw) if raw.strip() else {}
    except ValueError:
        payload = {}
    if not isinstance(payload, dict):
        payload = {}
    stop_active = payload.get("stop_hook_active") is True
    event = "SessionEnd" if payload.get("hook_event_name") == "SessionEnd" else "Stop"
    transcript = payload.get("transcript_path") or ""
    worker = os.environ.get("WIKI_AUTOCOMMIT_WORKER") == "1"

    kb = os.path.expanduser(os.environ.get("CLAUDE_PLUGIN_OPTION_WIKI_ROOT")
                            or os.environ.get("WIKI_ROOT") or "~/wiki")
    try:
        os.chdir(kb)
    except OSError:
        return 0
    rc, gd, _ = git("rev-parse", "--absolute-git-dir")
    if rc:
        return 0
    se_log = os.path.join(gd, "compendium", "session-end.log")
    name = os.path.basename(transcript)
    if event == "SessionEnd" and not worker:
        append_trimmed(se_log, f"{now()}\tstart\t{name}\n")

    result = {"rc": 1}      # an exception that escapes body() is logged as a failure
    try:
        result["rc"] = body(kb, gd, event, stop_active, transcript, raw, worker, se_log)
    finally:
        # A handed-off run's end line is the worker's to write, with the commit's result.
        if event == "SessionEnd" and result["rc"] != "handed-off":
            append_trimmed(se_log, f"{now()}\tend\t{name}\trc={result['rc']}\n")
    return 0 if result["rc"] == "handed-off" else result["rc"]


def body(kb, gd, event, stop_active, transcript, raw, worker, se_log):
    cfg = wikilib.load_config(kb)
    auto_commit = bool(cfg.get("auto_commit", True))
    auto_push = bool(cfg.get("auto_push", False))

    # Extension stop steps see the payload, once per stop chain; SessionEnd runs its own phase.
    guard_msg = warn = block = ""
    if event == "Stop" and not stop_active:
        try:
            res = json.loads(ext("run", "stop", kb, stdin=raw) or "{}")
        except ValueError:
            res = {}
        guard_msg, warn, block = res.get("context") or "", res.get("warn") or "", res.get("block") or ""
    elif event == "SessionEnd" and not worker:
        ext("run", "session-end", kb, stdin=raw)
    if not auto_commit:
        return finish(0, guard_msg, warn, block)

    lock = os.path.join(gd, "wiki-auto-commit.lock")
    if not take_lock(lock):
        return finish(0, guard_msg, warn, block)
    try:
        # Extension steps that commit on their own (e.g. a daily expiry), inside the lock.
        if event == "Stop":
            ext("run", "stop-pre-commit", kb)
        dirty, upstream, ahead = status(kb)
        failed = os.path.join(kb, ".auto-commit-failed")
        if not dirty:
            # A clean tree means an earlier failure was resolved, by this hook or by hand.
            remove(failed)
        elif event == "SessionEnd" and not worker:
            release_lock(lock)
            if hand_off(raw):
                append_trimmed(se_log, f"{now()}\thanded-off\t{os.path.basename(transcript)}\n")
                return "handed-off"
            if not take_lock(lock):
                return 0
        if dirty:
            # The engine that judges: normally this plugin's; while a wiki still runs a legacy
            # extension inside its own vendored engine, only that engine knows its gates.
            lint_h = HERE
            if os.path.isfile(os.path.join(kb, "hooks", "lint.sh")) and ext("legacy", kb).strip():
                lint_h = os.path.join(kb, "hooks")
            run = Run(kb, gd, event, transcript)
            can_block = event == "Stop" and not stop_active
            stop = run.commit(lint_h, gate_re(kb), can_block, guard_msg)
            if stop is not None:
                return stop if stop == 2 else finish(stop, guard_msg, warn, block)
            hook_rc = 0
            if run.held:
                py = os.path.join(HERE, "wiki-python.sh")
                with open(failed, "w", encoding="utf-8", newline="\n") as fh:
                    fh.write(f"auto-commit held back {time.strftime('%Y-%m-%d %H:%M')} -- these "
                             f"pages fail the commit gate and stay uncommitted:\n"
                             + "\n".join(run.fails) + "\n"
                             f"Fix: frontmatter with bash \"{py}\" \"{kb}/bin/wiki-fm\" set <page> "
                             f"<field>=<value>; an ORPHAN or\nUNINDEXED page by linking it from its "
                             f"folder's index.md; any other line by editing the page named.\n")
                if run.mine and event == "Stop":
                    sys.stderr.write("wiki: still failing after one fix attempt, held back: "
                                     + " ".join(run.held) + "\n")
                    hook_rc = 1
        else:
            hook_rc = 0
        if auto_push:
            push(kb, dirty, ahead, upstream)
        # A breadcrumb outlives the problem once the owner pushes by hand.
        if os.path.exists(os.path.join(kb, ".push-failed")) and upstream:
            if git("rev-list", "--count", "@{u}..HEAD")[1] == "0":
                remove(os.path.join(kb, ".push-failed"))
        return finish(hook_rc, guard_msg, warn, block)
    finally:
        release_lock(lock)


def _term(signum, frame):
    raise SystemExit(128 + signum)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, _term)
    if hasattr(signal, "SIGINT"):
        signal.signal(signal.SIGINT, _term)
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(newline="\n")
        except (AttributeError, ValueError):
            pass
    sys.exit(main())
