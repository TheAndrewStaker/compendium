#!/usr/bin/env python3
"""Extension runner: the one seam where core calls add-on steps, in core's order (api 1).

Core's own scripts call it at five fixed points; none of them names an add-on. Ordering is the
reason it exists: Claude Code runs hooks from different plugins in parallel, so work that must
happen inside git's commit gate, or once per turn beside auto-commit, has to be called by core.

Enable: list "<name>" under "extensions" in wiki.config.json. Files: <wiki>/.wiki/ext/<name>/
(the add-on's setup copies them there), or a built-in at <engine>/ext/<name>/, which also runs
when its "enabled_by" config key is set. Nothing enabled => nothing runs and nothing is started.

ext.json: {"api": 1, "name": "x", "gate_codes": ["X-FAIL"], "fail_message": "...",
           "phases": {"<phase>": [{"run": "script.py {root}", "outputs": ["gen.md"]}]}}
run:      argv; a relative script path is the extension's own; .py or .sh; cwd = wiki root.
          Placeholders: {root} {engine} {config:dotted.key}.
Env:      WIKI_ROOT WIKI_REPO WIKI_EXT_DIR WIKI_EXT_NAME WIKI_CORE_LIB WIKI_CORE_BIN.

Phases, in core's order:
  pre-commit-generate  inside git pre-commit, before lint: write generated files; core stages
                       the step's "outputs". Output is shown on stderr; exit status ignored.
  check                inside lint: print "  CODE path message" lines, then a last line
                       "EXT <name> fail=<n> warn=<n> [counter=<n>...]". fail>0 refuses the
                       commit. A crash, a missing line, a missing script or an api other than 1
                       FAILS CLOSED. Judge what is being committed: when WIKI_CHECK_INDEX=1, read
                       pages from git's index (`git ls-files`, `git show :<path>`; git honours the
                       GIT_INDEX_FILE it inherits), not the working tree, or a page held back on
                       disk refuses every other commit.
  session-context      session start, read-only. stdin = hook payload; stdout = text or JSON
                       {"context","warn"}. The runner also returns each step's context under
                       "steps" ({"ext","name","step","id","command","context"}), so core can
                       hold the hook's context to context_max_chars by dropping whole steps.
                       A step's "id" (letters, digits, "_", ".", "-"; unique in the phase)
                       names it as provider ext:<extension>:<id>. A wiki that sets
                       context_blocks in wiki.config.json gives each provider a ceiling there;
                       its commit gate refuses a step with no id or no ceiling, and its
                       session start leaves such a step out.
  subagent-context     a subagent starts (Claude Code SubagentStart; it gets no session start),
                       read-only. stdin = hook payload (agent_type, cwd); stdout as
                       session-context; only "context" is used, and every subagent pays for it,
                       so keep it to what a subagent must know. Older cores skip this phase.
                       All its steps together get DEADLINES["subagent-context"] seconds.
  stop                 once per stop chain, before auto-commit. stdin = hook payload; stdout =
                       JSON {"context","warn","block"}. "context" reaches the model and costs it
                       a turn; "warn" is shown to the user only; emit either only when it matters.
Time limits per step: 10 s for pre-commit-generate and check, 2 s for session-context,
subagent-context and stop (LIMITS). A step past its limit is stopped with its process tree: a
check fails closed, any other step is skipped with a warning. Slower work: start it detached and
own its queuing.
Every failure names the way out: fix the extension, or unlist it.
Anything else (a git post-commit hook, a CLI, validation before a write) is the extension's own.
An extension gates its own features: in its scripts, or by leaving the step out of ext.json.

Usage: ext.py run PHASE WIKI_ROOT [--repo NAME] | ext.py gate-codes WIKI_ROOT | ext.py list WIKI_ROOT
"""
import json
import os
import posixpath
import re
import shlex
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wikilib  # noqa: E402

API = 1
PHASES = ("pre-commit-generate", "check", "session-context", "subagent-context", "stop")
JSON_PHASES = ("session-context", "subagent-context", "stop")
# Seconds per step. The gate phases run inside git commit (no limit of its own) and the Stop hook;
# the per-turn phases share the harness's turn budget (30 s is the smallest among supported
# harnesses). Measured steps take <= 0.3 s. A check past its limit fails closed.
LIMITS = {"pre-commit-generate": 10, "check": 10, "session-context": 2, "subagent-context": 2,
          "stop": 2}
# Seconds for all steps of a phase together; a step past it is skipped with a warning.
DEADLINES = {"subagent-context": 5}
STEP_PHASES = ("session-context", "subagent-context")
SUMMARY_RE = re.compile(r"^EXT (\S+) fail=(\d+) warn=(\d+)((?: [\w.-]+=\d+)*)\s*$")


def _config_get(cfg, dotted):
    cur = cfg
    for part in dotted.split("."):
        if not isinstance(cur, dict):
            return ""
        cur = cur.get(part)
    return "" if cur is None or isinstance(cur, (dict, list)) else str(cur)


def off_hint(name, man=None):
    """How to turn an extension off: every gate failure names the way out."""
    keys = (man or {}).get("enabled_by") or []
    if keys:
        return f"to turn it off, unset {', '.join(keys)} in wiki.config.json"
    return f"to turn it off, remove \"{name}\" from \"extensions\" in wiki.config.json"


def run_step(cmd, kb, env, payload, limit):
    """(returncode, stdout, stderr, timed_out). A step past its limit is killed with its whole
    process tree, so a grandchild holding the pipes cannot keep the hook waiting."""
    kw = {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP} if os.name == "nt" \
        else {"start_new_session": True}
    p = subprocess.Popen(cmd, cwd=kb, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace", **kw)
    try:
        out, err = p.communicate(payload, timeout=limit)
        return p.returncode, out, err, False
    except subprocess.TimeoutExpired:
        if os.name == "nt":
            subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], capture_output=True)
        else:
            import signal
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                p.kill()
        try:
            out, err = p.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            out, err = "", ""
        return None, out or "", err or "", True


def discover(kb, cfg, staged=False):
    """[(name, dir, manifest-or-None, problem-or-None)] for every enabled extension. staged=True
    at the commit gate (WIKI_CHECK_INDEX=1): a resident manifest is read from git's index, so
    the commit is judged by what it records, not by the working tree; absent from the index,
    the built-in of that name is used, as when the resident directory is absent."""
    listed = cfg.get("extensions")
    listed = [str(n) for n in listed] if isinstance(listed, list) else []
    builtin_root = os.path.join(HERE, "ext")
    builtins = sorted(os.listdir(builtin_root)) if os.path.isdir(builtin_root) else []
    out = []
    at_gate = staged and os.environ.get("WIKI_CHECK_INDEX") == "1"
    for name in dict.fromkeys(listed + builtins):
        resident = os.path.join(kb, ".wiki", "ext", name)
        text = None
        if at_gate:
            r = subprocess.run(["git", "show", f":.wiki/ext/{name}/ext.json"], cwd=kb,
                               capture_output=True)
            if r.returncode == 0:
                text = r.stdout.decode("utf-8", "replace")
            d = resident if text is not None else os.path.join(builtin_root, name)
        else:
            d = resident if os.path.isfile(os.path.join(resident, "ext.json")) \
                else os.path.join(builtin_root, name)
        try:
            if text is not None:
                man = json.loads(text)
            else:
                with open(os.path.join(d, "ext.json"), encoding="utf-8") as fh:
                    man = json.load(fh)
            if staged and not isinstance(man, dict):
                raise ValueError("not a JSON object")
        except (OSError, ValueError) as e:
            if staged and text is not None and name not in listed:
                out.append((name, d, None, f"EXT-MISSING {name}: its resident ext.json in the "
                            f"commit is unreadable ({e}); fix it, or remove it"))
            elif name in listed:
                out.append((name, d, None, f"EXT-MISSING {name}: listed in wiki.config.json "
                            f"\"extensions\" but its ext.json is missing or unreadable ({e}); "
                            f"reinstall it, or {off_hint(name)}"))
            continue
        if name not in listed:      # a built-in runs only when its config key is set
            keys = man.get("enabled_by") or []
            if not any(cfg.get(k) not in (None, False, "", {}, []) for k in keys):
                continue
        problem = None
        if man.get("api") != API or isinstance(man.get("api"), bool):
            problem = (f"EXT-API {name}: declares api {man.get('api')!r}; this core runs api "
                       f"{API}. Update the extension, or {off_hint(name, man)}")
        out.append((name, d, man, problem))
    return out


def expand(tok, kb, cfg):
    def sub(m):
        key = m.group(1)
        if key.startswith("config:"):
            return _config_get(cfg, key[7:])
        return {"root": kb, "engine": HERE}.get(key, m.group(0))
    return re.sub(r"\{([\w:.-]+)\}", sub, tok)


def command(step, ext_dir, kb, cfg):
    toks = [expand(t, kb, cfg) for t in shlex.split(step.get("run", ""))]
    if not toks:
        return None, "empty run"
    script = os.path.normpath(os.path.join(ext_dir, toks[0]))
    if not os.path.isfile(script):
        return None, f"missing script {script}"
    return ["bash" if script.endswith(".sh") else sys.executable, script] + toks[1:], None


def env_for(kb, name, ext_dir, repo):
    env = dict(os.environ, WIKI_ROOT=kb, WIKI_REPO=repo, WIKI_EXT_DIR=ext_dir,
               WIKI_EXT_NAME=name, WIKI_CORE_LIB=HERE,
               WIKI_CORE_BIN=os.path.normpath(os.path.join(HERE, "..", "bin")),
               PYTHONUTF8="1", PYTHONDONTWRITEBYTECODE="1")
    env["PYTHONPATH"] = HERE + (os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    return env


def parse_json_out(text):
    text = text.strip()
    try:
        d = json.loads(text) if text else {}
        if isinstance(d, dict):
            return {k: str(d[k]) for k in ("context", "warn", "block") if d.get(k)}
    except ValueError:
        pass
    return {"context": text}


def run_phase(phase, kb, repo=""):
    """Run every enabled extension's steps for one phase. Returns the exit code (2 when a check
    fails closed); JSON phases print one aggregated {"context","warn","block"} object."""
    cfg = wikilib.load_config(kb)
    exts = discover(kb, cfg)
    if not exts:
        return 0
    alloc = wikilib.context_ceilings(cfg)[0]
    payload = sys.stdin.read() if phase in JSON_PHASES and not sys.stdin.isatty() else ""
    agg, rc, step_out = {"context": [], "warn": [], "block": []}, 0, []
    import time
    total = os.environ.get("WIKI_EXT_DEADLINE") or DEADLINES.get(phase)
    end = time.monotonic() + float(total) if total else None

    def problem(msg):
        nonlocal rc
        if phase == "check":
            print(f"  {msg}", file=sys.stderr)
            rc = 2
        elif phase in JSON_PHASES:
            agg["warn"].append(msg)
        else:
            print(f"wiki: {msg}", file=sys.stderr)

    for name, d, man, prob in exts:
        steps = (man or {}).get("phases", {}).get(phase) or []
        if prob:
            problem(prob)
            continue
        env, summaries, seen = env_for(kb, name, d, repo), [], set()
        for i, step in enumerate(steps):
            if phase == "session-context" and alloc is not None:
                # A wiki with context_blocks runs only declared steps that have a ceiling,
                # judged before the step is parsed or started.
                pid, why = wikilib.step_provider(
                    name, i + 1, step.get("id") if isinstance(step, dict) else None)
                if not why and pid in seen:
                    why = f"{pid}: two session-context steps share this id"
                if not why and pid not in alloc:
                    why = f"{pid} has no ceiling in context_blocks"
                if why:
                    problem(f"{why}; not shown")
                    continue
                seen.add(pid)
            cmd, err = command(step, d, kb, cfg)
            if err:
                problem(f"EXT-MISSING {name}: {phase} step {i + 1}: {err}; {off_hint(name, man)}")
                continue
            limit = float(os.environ.get("WIKI_EXT_TIMEOUT") or LIMITS[phase])
            if end is not None:
                left = end - time.monotonic()
                if left <= 0:
                    problem(f"EXT-DEADLINE {name}: {phase} step {i + 1} skipped; the phase's "
                            f"steps together passed {float(total):g}s. {off_hint(name, man)}")
                    continue
                limit = min(limit, left)
            code, out, errout, timed_out = run_step(cmd, kb, env, payload, limit)
            if timed_out:
                verdict = "failing closed" if phase == "check" else "skipped"
                problem(f"EXT-TIMEOUT {name}: {phase} step {i + 1} ran past {limit:g}s and was "
                        f"stopped; {verdict}. Start slow work detached; {off_hint(name, man)}")
                continue
            r = subprocess.CompletedProcess(cmd, code, out, errout)
            if phase == "pre-commit-generate":
                sys.stderr.write(r.stdout + r.stderr)
                for o in step.get("outputs") or []:
                    rel = expand(o, kb, cfg)
                    rel = posixpath.normpath(rel) if rel else ""
                    if rel and not rel.startswith(("/", "..")) and os.path.exists(os.path.join(kb, rel)):
                        subprocess.run(["git", "-C", kb, "add", "--", rel], capture_output=True)
                continue
            if phase == "check":
                lines = r.stdout.splitlines()
                m = next((m for m in (SUMMARY_RE.match(l) for l in reversed(lines)) if m), None)
                if m is None or m.group(1) != name:
                    print(f"  EXT-CRASH {name}: check step {i + 1} ended without its "
                          f"'EXT {name} fail=<n> warn=<n>' line (exit {r.returncode}); "
                          f"failing closed. Update the extension, or {off_hint(name, man)}",
                          file=sys.stderr)
                    if r.stderr.strip():
                        print(r.stderr.rstrip(), file=sys.stderr)
                    rc = 2
                    continue
                for l in lines:
                    if l.startswith("  "):
                        print(l)
                summaries.append(m)
                continue
            parsed = parse_json_out(r.stdout)
            for k, v in parsed.items():
                agg[k].append(v)
            if phase in STEP_PHASES and parsed.get("context"):
                step_out.append({"ext": name, "name": os.path.basename(cmd[1]),
                                 "step": i + 1, "id": step.get("id"),
                                 "command": " ".join(shlex.quote(t) for t in cmd),
                                 "context": parsed["context"]})
        if summaries:
            fail = sum(int(m.group(2)) for m in summaries)
            warn = sum(int(m.group(3)) for m in summaries)
            counters = {}
            for m in summaries:
                for k, v in re.findall(r"([\w.-]+)=(\d+)", m.group(4)):
                    counters[k] = counters.get(k, 0) + int(v)
            print(f"EXT {name} fail={fail} warn={warn}" + "".join(f" {k}={v}" for k, v in counters.items()))
            if fail:
                print(f"EXT-FAILMSG {name} {man.get('fail_message') or f'extension {name} gate failures'}")
    if phase in JSON_PHASES:
        res = {k: "\n\n".join(v) for k, v in agg.items() if v}
        if step_out:
            res["steps"] = step_out
        if res:
            print(json.dumps(res))
    return rc


def run_one(kb, ext_name, step_id, repo=""):
    """(rc, text, error) of one session-context step, found by its id, run alone with the
    given repository and an empty payload: a cut block's pointer, so it runs nothing else."""
    for name, d, man, prob in discover(kb, wikilib.load_config(kb)):
        if name != ext_name:
            continue
        if prob:
            return 2, "", prob
        steps = ((man or {}).get("phases") or {}).get("session-context") or []
        step = next((st for st in steps if isinstance(st, dict) and st.get("id") == step_id), None)
        if step is None:
            return 1, "", f"extension {ext_name} has no session-context step with id {step_id}"
        cmd, err = command(step, d, kb, wikilib.load_config(kb))
        if err:
            return 2, "", f"ext:{ext_name}:{step_id}: {err}"
        code, out, errout, timed_out = run_step(cmd, kb, env_for(kb, name, d, repo), "",
                                                LIMITS["check"])
        # Session start keeps a step's stdout whatever its exit status; so does this.
        text = parse_json_out(out).get("context", "")
        if timed_out or code != 0:
            return 2, text, (f"ext:{ext_name}:{step_id} "
                             + ("timed out" if timed_out else f"exited {code}: {errout.strip()}"))
        return 0, text, None
    return 1, "", f"no enabled extension {ext_name}"


def gate_codes(kb):
    codes = [str(c) for _, _, man, prob in discover(kb, wikilib.load_config(kb))
             if man and not prob for c in man.get("gate_codes") or []]
    return list(dict.fromkeys(codes))


def main(argv):
    if len(argv) < 2 or argv[0] not in ("run", "gate-codes", "list") \
            or (argv[0] == "run" and (len(argv) < 3 or argv[1] not in PHASES)):
        print(__doc__, file=sys.stderr)
        return 2
    if argv[0] == "run":
        rest = argv[3:]
        repo = rest[rest.index("--repo") + 1] if "--repo" in rest[:-1] else ""
        return run_phase(argv[1], os.path.abspath(os.path.expanduser(argv[2])), repo)
    kb = os.path.abspath(os.path.expanduser(argv[1]))
    if argv[0] == "gate-codes":
        print(" ".join(gate_codes(kb)))
    else:
        for name, d, man, prob in discover(kb, wikilib.load_config(kb)):
            print(f"{name}\t{(man or {}).get('api', '?')}\t{d}\t{prob or 'ok'}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
