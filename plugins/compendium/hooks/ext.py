#!/usr/bin/env python3
"""Extension runner: core's one way to run add-on steps, in core's order (contract v1).

Core owns every lifecycle script (pre-commit, lint.sh, auto-commit.sh, session-status.sh);
none of them names an add-on. They call this runner at fixed points ("phases"), and the runner
runs whatever enabled extensions registered for that phase. Hooks from different plugins run
in parallel in no defined order, so ordered add-on work has to be called by core like this.

Where an extension lives:
  <wiki>/.wiki/ext/<name>/ext.json    wiki-resident (vendored by the add-on's setup); enabled
                                      by listing <name> under "extensions" in wiki.config.json
  <engine>/ext/<name>/ext.json        built-in, shipped with core; enabled by listing it, or by
                                      its "enabled_by" (config keys, or "always")
A wiki-resident copy wins over a built-in of the same name.

ext.json:
  {"api": 1, "name": "x", "version": "...", "gate_codes": ["X-FAIL"],
   "enabled_by": ["some_key"],                       (built-ins only)
   "phases": {"<phase>": [{"run": "script.py --flag {root}", ...options}]}}

Placeholders in run/outputs/label/if_exists: {root} {engine} {ext} {repo} {config:dotted.key}.
A placeholder that expands to nothing drops itself and the --flag in front of it.
A script path is resolved against the extension's own directory.
Any step may carry "if_exists": "<wiki-relative path>" to run only when that path exists.
"fail_message" (top level) is what the lint prints when the extension's gate fails.

Phases and what the runner does with each step:
  pre-commit-generate  stdout passes through; stderr dropped unless "stderr": "show";
                       "stream": "stderr" sends stdout to stderr; "outputs" are staged;
                       "index": true runs it with WIKI_CHECK_INDEX=1 (read the index being
                       committed) and leaves staging its outputs to the step
  check                stdout must end with "EXT <name> fail=<n> warn=<n> [counter=<n>...]";
                       detail lines and that line are printed; a crash, a missing line, an
                       unsupported api or a missing script FAILS CLOSED (exit 2)
  stop-pre-commit      "once_per": "day" runs at most once a day (stamp in the git dir);
                       stderr goes to <git-dir>/compendium/ext-<name>.err, cleared on success
                       or on "skip_exit"
  stop, session-end, session-context
                       "stdin": true passes the hook payload; stdout is JSON
                       {"context","warn","block"} (plain text counts as context);
                       "label" prefixes non-empty context
  post-commit          run by hooks/post-commit after every commit, any client; output and exit
                       status are ignored, so a step must be quick (start slow work detached)
  fm-validate          called in-process by bin/wiki-fm (fm_validate below), never by a hook.
                       stdin is JSON {"root","rel","old_fm","pre_fm","new_fm","updates"}:
                       old_fm is the page at HEAD, pre_fm before this edit, new_fm after it
                       (timestamp already touched), updates the fields the user set. stdout
                       is JSON {"updates": {field: value}, "block": "why"}; a non-empty block
                       refuses the write. A crash or non-JSON output skips that validator
                       (the commit gate stays authoritative).
Aggregated JSON is printed for stop / session-end / session-context.
pre-commit-generate --no-stage runs the steps without staging their outputs (wiki-fm's
regeneration after a write).

API skew: API_SUPPORTED lists the api versions core still runs; an older supported one runs
with an EXT-API-DEPRECATED warning. Anything else (newer, unknown, not an integer) skips the
extension everywhere and refuses the commit with EXT-API and the fix.

Usage:
  ext.py list WIKI_ROOT
  ext.py gate-codes WIKI_ROOT
  ext.py legacy WIKI_ROOT        one line per LEGACY extension the wiki uses but does not run
  ext.py run PHASE WIKI_ROOT [--repo NAME] [--no-stage]
"""
import glob
import json
import os
import posixpath
import re
import shlex
import subprocess
import sys
import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wikilib  # noqa: E402

API_CURRENT = 1
API_SUPPORTED = (1,)
# Tests only: "<current>:<supported,...>" simulates a later core, to exercise the deprecation path.
if os.environ.get("WIKI_EXT_TEST_API"):
    _c, _s = os.environ["WIKI_EXT_TEST_API"].split(":")
    API_CURRENT, API_SUPPORTED = int(_c), tuple(int(x) for x in _s.split(","))
PHASES = ("pre-commit-generate", "check", "stop-pre-commit", "stop", "session-end",
          "session-context", "post-commit", "fm-validate")
JSON_PHASES = ("stop", "session-end", "session-context")
SUMMARY_RE = re.compile(r"^EXT (\S+) fail=(\d+) warn=(\d+)((?: [\w.-]+=\d+)*)\s*$")


# Transition data, the one place core names an add-on (remove one release after the 0.2
# cutover): extensions that used to ship inside core, the config keys and STATE.md marker that
# prove a wiki was using one, and how to get it back. A wiki that carries the evidence but does
# not list the extension is told so at session start and every Stop, and core re-vendoring
# refuses (it would delete the old engine's copy while nothing replaces it).
LEGACY = {
    "worktrack": {
        "config_keys": ["initiative_schema", "log_guard", "aims", "worktrack"],
        # Usage evidence: (recursive glob, regex a file must match). index.md never counts: the
        # old core template created initiatives/, open-asks/ and STATE's board markers in every
        # wiki, used or not. A journal counts only in the add-on's line format, so a plain
        # personal journal/ folder is not mistaken for work tracking.
        "evidence": [("initiatives/**/*.md", r"(?m)^type: *initiative\s*$"),
                     ("journal/*.md", r"(?m)^(- )?\d\d:\d\d · \S+ · "),
                     ("open-asks/**/*.md", r"(?m)^- \S")],
        # The old engine's gate codes: while the wiki's own (old) engine is still the judge,
        # callers must recognise its gate lines.
        "gate_codes": ["INIT-FAIL"],
        "fix": "install compendium-worktrack@compendium if needed, then run "
               "/compendium-worktrack:worktrack-setup",
    },
}


def legacy_unregistered(kb, cfg):
    """[(name, fix)] for legacy extensions this wiki shows evidence of but does not run."""
    listed = cfg.get("extensions") or []
    declined = cfg.get("extensions_declined") or []
    if not isinstance(listed, list):
        listed = []
    if not isinstance(declined, list):
        declined = []
    out = []
    for name, spec in LEGACY.items():
        if name in listed or name in declined:
            continue
        hit = any(cfg.get(k) not in (None, False, "", {}, []) for k in spec["config_keys"])
        for pattern, needle in spec["evidence"] if not hit else []:
            for path in glob.glob(os.path.join(kb, pattern), recursive=True):
                if os.path.basename(path) == "index.md":
                    continue
                try:
                    with open(path, encoding="utf-8", errors="replace") as fh:
                        if re.search(needle, fh.read()):
                            hit = True
                            break
                except OSError:
                    pass
            if hit:
                break
        if hit:
            out.append((name, spec["fix"]))
    return out


def legacy_message(name, fix):
    return (f"{name} is not running for this wiki: {fix} (or, to drop it on purpose: "
            f"wiki-vendor --install <wiki> --force-core-only, which records the choice)")


def _config_get(cfg, dotted):
    cur = cfg
    for part in dotted.split("."):
        if not isinstance(cur, dict):
            return ""
        cur = cur.get(part)
    return "" if cur is None or isinstance(cur, (dict, list)) else str(cur)


def _enabled_by(spec, cfg):
    if spec == "always":
        return True
    keys = [spec] if isinstance(spec, str) else (spec or [])
    return any(cfg.get(k) not in (None, False, "", {}, []) for k in keys)


def discover(kb, cfg):
    """[(name, dir, manifest-or-None, problem-or-None)] for every enabled extension."""
    listed = cfg.get("extensions") or []
    if not isinstance(listed, list):
        listed = []
    found = {}
    builtin_root = os.path.join(HERE, "ext")
    builtins = sorted(os.listdir(builtin_root)) if os.path.isdir(builtin_root) else []
    names = list(dict.fromkeys([str(n) for n in listed] + builtins))
    out = []
    for name in names:
        resident = os.path.join(kb, ".wiki", "ext", name)
        builtin = os.path.join(builtin_root, name)
        d = resident if os.path.isfile(os.path.join(resident, "ext.json")) else builtin
        mpath = os.path.join(d, "ext.json")
        if not os.path.isfile(mpath):
            if name in listed:
                out.append((name, resident, None,
                            f"EXT-MISSING {name}: listed in wiki.config.json \"extensions\" but "
                            f"{os.path.relpath(resident, kb)}/ext.json is missing"))
            continue
        try:
            with open(mpath, encoding="utf-8") as fh:
                man = json.load(fh)
        except (OSError, ValueError) as e:
            out.append((name, d, None, f"EXT-MISSING {name}: unreadable ext.json ({e})"))
            continue
        if d == builtin and name not in listed and not _enabled_by(man.get("enabled_by"), cfg):
            continue
        api = man.get("api")
        problem = None
        if not isinstance(api, int) or isinstance(api, bool) or api not in API_SUPPORTED:
            problem = (f"EXT-API {name}: declares api {api!r}; this core runs api "
                       f"{', '.join(map(str, API_SUPPORTED))}. Fix: re-vendor core and the "
                       f"extension together (the add-on's setup skill), or remove \"{name}\" "
                       f"from \"extensions\" in wiki.config.json")
        out.append((name, d, man, problem))
        found[name] = d
    return out


def deprecated(man):
    api = man.get("api")
    return isinstance(api, int) and api in API_SUPPORTED and api < API_CURRENT


def expand(tok, ctx, cfg):
    def sub(m):
        key = m.group(1)
        if key.startswith("config:"):
            return _config_get(cfg, key[7:])
        return ctx.get(key, m.group(0))
    return re.sub(r"\{([\w:.-]+)\}", sub, tok)


def command(step, ext_dir, ctx, cfg):
    toks = []
    for raw in shlex.split(step.get("run", ""), posix=True):
        t = expand(raw, ctx, cfg)
        if raw != t and t == "":
            # an empty placeholder drops itself and the --flag in front of it
            if toks and toks[-1].startswith("--"):
                toks.pop()
            continue
        toks.append(t)
    if not toks:
        return None, "empty run"
    script = toks[0] if os.path.isabs(toks[0]) else os.path.normpath(os.path.join(ext_dir, toks[0]))
    if not os.path.isfile(script):
        return None, f"missing script {script}"
    if script.endswith(".sh"):
        return ["bash", script] + toks[1:], None
    return [sys.executable, script] + toks[1:], None


def env_for(kb, name, ext_dir):
    env = dict(os.environ)
    bin_dir = os.path.normpath(os.path.join(HERE, "..", "bin"))
    env.update({"WIKI_ROOT": kb, "WIKI_EXT_DIR": ext_dir, "WIKI_EXT_NAME": name,
                "WIKI_EXT_API": str(API_CURRENT), "WIKI_CORE_LIB": HERE, "WIKI_CORE_BIN": bin_dir,
                "PYTHONUTF8": "1", "PYTHONDONTWRITEBYTECODE": "1"})
    env["PYTHONPATH"] = HERE + (os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    return env


def git_dir(kb):
    r = subprocess.run(["git", "-C", kb, "rev-parse", "--absolute-git-dir"],
                       capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def parse_json_out(text):
    text = text.strip()
    if not text:
        return {}
    try:
        d = json.loads(text)
        if isinstance(d, dict):
            return {k: str(d[k]) for k in ("context", "warn", "block") if d.get(k)}
    except ValueError:
        pass
    return {"context": text}


# A field an fm-validate step may add: a plain YAML key, one line. A hung validator is skipped.
FIELD_KEY = re.compile(r"^[A-Za-z_][A-Za-z0-9_.-]*$")
FM_VALIDATE_TIMEOUT = 20


def fm_validate(kb, payload):
    """Run every enabled extension's fm-validate steps. Returns (updates, blocks, notes):
    merged updates (earlier extensions win a key; the caller lets the user's own keys win),
    refusal messages, and one note per validator that failed and was skipped."""
    cfg = wikilib.load_config(kb)
    updates, blocks, notes = {}, [], []
    data = json.dumps(payload)
    for name, d, man, problem in discover(kb, cfg):
        steps = (man or {}).get("phases", {}).get("fm-validate") or []
        if problem:
            if steps or man is None:
                notes.append(f"validation skipped ({problem.split(':', 1)[0]})")
            continue
        ctx = {"root": kb, "engine": HERE, "ext": d, "repo": ""}
        for i, step in enumerate(steps):
            # Anything wrong with a validator skips it; it never blocks the write.
            try:
                cmd, err = command(step, d, ctx, cfg)
                if err:
                    raise ValueError(err)
                r = subprocess.run(cmd, cwd=kb, env=env_for(kb, name, d), capture_output=True,
                                   text=True, encoding="utf-8", errors="replace", input=data,
                                   timeout=FM_VALIDATE_TIMEOUT)
                out = json.loads(r.stdout or "{}")
                upd = out.get("updates") if isinstance(out, dict) else None
                if r.returncode != 0 or not isinstance(out, dict) \
                        or not isinstance(upd or {}, dict):
                    raise ValueError(f"exit {r.returncode}")
                upd = {str(k): "" if v is None else str(v) for k, v in (upd or {}).items()}
                bad = [k for k, v in upd.items()
                       if not FIELD_KEY.match(k) or "\n" in v or "\r" in v]
                if bad:
                    raise ValueError(f"not a one-line frontmatter field: {bad[0]!r}")
            except Exception as e:  # noqa: BLE001
                notes.append(f"validation skipped (extension {name} failed: {e})")
                continue
            if out.get("block"):
                blocks.append(str(out["block"]))
            for k, v in upd.items():
                updates.setdefault(k, v)
    return updates, blocks, notes


def run_phase(phase, kb, repo="", stage=True):
    cfg = wikilib.load_config(kb)
    stdin_data = sys.stdin.read() if phase in JSON_PHASES and not sys.stdin.isatty() else ""
    agg = {"context": [], "warn": [], "block": []}
    rc_out = 0
    gd = git_dir(kb)
    for name, d, man, problem in discover(kb, cfg):
        steps = (man or {}).get("phases", {}).get(phase) or []
        if problem:
            if phase == "check":
                print(f"  {problem}", file=sys.stderr)
                rc_out = 2
            elif phase in JSON_PHASES:
                agg["warn"].append(problem)
            else:
                print(f"wiki: {problem}", file=sys.stderr)
            continue
        if not steps:
            continue
        if deprecated(man):
            msg = (f"EXT-API-DEPRECATED {name}: api {man.get('api')} still runs, but this core "
                   f"is at api {API_CURRENT}; update the extension")
            if phase in JSON_PHASES:
                agg["warn"].append(msg)
            elif phase == "check":
                print(f"  {msg}")
        ctx = {"root": kb, "engine": HERE, "ext": d, "repo": repo}
        env = env_for(kb, name, d)
        summaries = []
        for i, step in enumerate(steps):
            if step.get("if_exists") and not os.path.exists(
                    os.path.join(kb, expand(step["if_exists"], ctx, cfg))):
                continue
            cmd, err = command(step, d, ctx, cfg)
            if err:
                msg = f"EXT-MISSING {name}: {phase} step {i + 1}: {err}"
                if phase == "check":
                    print(f"  {msg}", file=sys.stderr)
                    rc_out = 2
                elif phase in JSON_PHASES:
                    agg["warn"].append(msg)
                else:
                    print(f"wiki: {msg}", file=sys.stderr)
                continue
            if phase == "stop-pre-commit":
                rc_out = max(rc_out, _stop_pre_commit(step, cmd, env, kb, gd, name, i))
                continue
            if phase == "pre-commit-generate":
                stream = sys.stderr if step.get("stream") == "stderr" else sys.stdout
                # "index": the step reads the index being committed and stages its own outputs.
                own = bool(step.get("index")) and stage
                r = subprocess.run(cmd, cwd=kb, env=dict(env, WIKI_CHECK_INDEX="1") if own else env,
                                   capture_output=True, text=True, encoding="utf-8", errors="replace")
                if r.stdout:
                    stream.write(r.stdout)
                if step.get("stderr") == "show" and r.stderr:
                    sys.stderr.write(r.stderr)
                for o in (step.get("outputs") or []) if stage and not own else []:
                    rel = expand(o, ctx, cfg)
                    rel = posixpath.normpath(rel) if rel else ""
                    if rel and not rel.startswith(("/", "..")) and os.path.exists(os.path.join(kb, rel)):
                        subprocess.run(["git", "-C", kb, "add", "--", rel], capture_output=True)
                continue
            r = subprocess.run(cmd, cwd=kb, env=env, capture_output=True, text=True,
                               encoding="utf-8", errors="replace",
                               input=stdin_data if step.get("stdin") else "")
            if phase == "check":
                lines = r.stdout.splitlines()
                summary = next((m for m in (SUMMARY_RE.match(l) for l in reversed(lines)) if m), None)
                if summary is None or summary.group(1) != name:
                    print(f"  EXT-CRASH {name}: check step {i + 1} ended without its "
                          f"'EXT {name} fail=<n> warn=<n>' line (exit {r.returncode}); "
                          f"failing closed", file=sys.stderr)
                    if r.stderr.strip():
                        print(r.stderr.rstrip(), file=sys.stderr)
                    rc_out = 2
                    continue
                for l in lines:
                    if l.startswith("  "):
                        print(l)
                summaries.append(summary)
                continue
            out = parse_json_out(r.stdout)
            label = step.get("label")
            if label and out.get("context"):
                out["context"] = expand(label, ctx, cfg) + "\n" + out["context"]
            for k, v in out.items():
                agg[k].append(v)
        if phase == "check" and summaries:
            fail = sum(int(m.group(2)) for m in summaries)
            warn = sum(int(m.group(3)) for m in summaries)
            counters = {}
            for m in summaries:
                for k, v in re.findall(r"([\w.-]+)=(\d+)", m.group(4)):
                    counters[k] = counters.get(k, 0) + int(v)
            extra = "".join(f" {k}={v}" for k, v in counters.items())
            print(f"EXT {name} fail={fail} warn={warn}{extra}")
            if fail:
                why = man.get("fail_message") or f"extension {name} gate failures"
                print(f"EXT-FAILMSG {name} {why}")
    if phase in ("session-context", "stop"):
        for name, fix in legacy_unregistered(kb, cfg):
            agg["warn"].append(legacy_message(name, fix))
    if phase in JSON_PHASES:
        res = {k: "\n\n".join(v) for k, v in agg.items() if v}
        if res:
            print(json.dumps(res))
    return rc_out


def _stop_pre_commit(step, cmd, env, kb, gd, name, i):
    state = os.path.join(gd, "compendium") if gd else os.path.join(kb, ".compendium")
    os.makedirs(state, exist_ok=True)
    stamp = os.path.join(state, f"ext-{name}-{i}.day")
    err_path = os.path.join(state, f"ext-{name}.err")
    today = datetime.date.today().isoformat()
    if step.get("once_per") == "day":
        try:
            if open(stamp, encoding="utf-8").read().strip() == today:
                return 0
        except OSError:
            pass
    r = subprocess.run(cmd, cwd=kb, env=env, capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    skip = step.get("skip_exit")
    if r.returncode == 0 or (skip is not None and r.returncode == skip):
        if r.returncode == 0 and step.get("once_per") == "day":
            with open(stamp, "w", encoding="utf-8") as fh:
                fh.write(today + "\n")
        try:
            os.remove(err_path)
        except OSError:
            pass
    else:
        with open(err_path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(f"{name} {' '.join(os.path.basename(c) for c in cmd[1:2])} exit "
                     f"{r.returncode}\n{r.stderr}")
    return 0


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    action = argv[0]
    if action == "run":
        if len(argv) < 3 or argv[1] not in PHASES or argv[1] == "fm-validate":
            print(f"ext.py run: phase must be one of {', '.join(PHASES[:-1])} "
                  f"(fm-validate runs inside wiki-fm)", file=sys.stderr)
            return 2
        phase, kb = argv[1], os.path.abspath(os.path.expanduser(argv[2]))
        rest = argv[3:]
        repo = rest[rest.index("--repo") + 1] if "--repo" in rest[:-1] else ""
        return run_phase(phase, kb, repo, stage="--no-stage" not in rest)
    kb = os.path.abspath(os.path.expanduser(argv[1]))
    cfg = wikilib.load_config(kb)
    exts = discover(kb, cfg)
    if action == "list":
        for name, d, man, problem in exts:
            print(f"{name}\t{(man or {}).get('api', '?')}\t{d}\t{problem or 'ok'}")
        return 0
    if action == "legacy":
        for name, fix in legacy_unregistered(kb, cfg):
            print(legacy_message(name, fix))
        return 0
    if action == "gate-codes":
        codes = []
        for _, _, man, problem in exts:
            if man and not problem:
                codes += [str(c) for c in man.get("gate_codes") or []]
        for name, _ in legacy_unregistered(kb, cfg):
            codes += LEGACY[name].get("gate_codes", [])
        print(" ".join(dict.fromkeys(codes)))
        return 0
    print(f"ext.py: unknown action {action}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
