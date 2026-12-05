#!/usr/bin/env python3
"""SubagentStart body: run the subagent-context phase and return its text as the subagent's
additionalContext. A subagent gets no SessionStart, so this is the only wiki context it sees.

Usage: subagent-context.py WIKI_ROOT < hook-payload      Always exits 0; prints nothing when no
extension has anything to say. The context is held to context_max_chars (wikilib.fit_context):
whole steps are dropped from the last up, each named with the command that produced it.
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)


def repo_of(cwd):
    try:
        common = subprocess.run(["git", "-C", cwd, "rev-parse", "--path-format=absolute",
                                 "--git-common-dir"], capture_output=True, text=True,
                                timeout=2).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""
    return os.path.basename(os.path.dirname(common)) if common else ""


def main(argv):
    if not argv or not argv[0]:
        return 0
    kb = os.path.abspath(os.path.expanduser(argv[0]))
    raw = sys.stdin.read() if not sys.stdin.isatty() else ""
    import ext
    import wikilib
    cfg = wikilib.load_config(kb)
    if not ext.discover(kb, cfg):
        return 0
    try:
        cwd = str(json.loads(raw).get("cwd") or os.getcwd())
    except (ValueError, AttributeError):
        cwd = os.getcwd()
    try:
        r = subprocess.run([sys.executable, os.path.join(HERE, "ext.py"), "run",
                            "subagent-context", kb, "--repo", repo_of(cwd)], input=raw,
                           capture_output=True, text=True, cwd=kb,
                           timeout=ext.DEADLINES["subagent-context"] + ext.LIMITS["subagent-context"] + 5)
        res = json.loads(r.stdout or "null") or {}
    except (subprocess.SubprocessError, ValueError):
        res = {}
    if not isinstance(res, dict):
        res = {}
    steps = [st for st in res.get("steps") or [] if isinstance(st, dict) and st.get("context")]
    if not steps and res.get("context"):
        steps = [{"name": "extension context",
                  "command": f"python3 {HERE}/ext.py run subagent-context {kb}",
                  "context": str(res["context"])}]
    texts = wikilib.edge_strip(wikilib.step_texts([str(st["context"]) for st in steps]),
                               lead=True, tail="ws")
    if not "".join(texts):
        return 0
    blocks = [{"name": "wiki root line", "text": f"(wiki root: {kb})\n\n", "prio": 0, "how": kb}]
    blocks += [{"name": f"extension step {st['name']}", "text": t, "prio": 1 + n,
                "how": st.get("command", "")}
               for n, (st, t) in enumerate(zip(steps, texts)) if t]
    cap, cap_warn = wikilib.context_cap(cfg)
    text, fit = wikilib.fit_context(blocks, cap)
    out = {"hookSpecificOutput": {"hookEventName": "SubagentStart", "additionalContext": text}}
    warns = [w for w in (wikilib.budget_warning("subagent context", fit), cap_warn) if w]
    if warns:
        out["systemMessage"] = wikilib.cap_message("wiki: " + " | ".join(warns), cap)
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception:  # never break a subagent's start
        sys.exit(0)
