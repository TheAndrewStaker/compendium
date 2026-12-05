#!/usr/bin/env python3
"""SubagentStart body: run the subagent-context phase and return its text as the subagent's
additionalContext. A subagent gets no SessionStart, so this is the only wiki context it sees.

Usage: subagent-context.py WIKI_ROOT < hook-payload      Always exits 0; prints nothing when no
extension has anything to say.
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
    kb = argv[0] if argv else ""
    raw = sys.stdin.read() if not sys.stdin.isatty() else ""
    import ext
    import wikilib
    if not kb or not ext.discover(kb, wikilib.load_config(kb)):
        return 0
    try:
        cwd = str(json.loads(raw).get("cwd") or os.getcwd())
    except (ValueError, AttributeError):
        cwd = os.getcwd()
    r = subprocess.run([sys.executable, os.path.join(HERE, "ext.py"), "run", "subagent-context",
                        kb, "--repo", repo_of(cwd)], input=raw, capture_output=True, text=True,
                       cwd=kb)
    try:
        ctx = str((json.loads(r.stdout or "null") or {}).get("context") or "").strip()
    except (ValueError, AttributeError):
        ctx = ""
    if ctx:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "SubagentStart",
                                                 "additionalContext": f"(wiki root: {kb})\n\n{ctx}"}}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception:  # never break a subagent's start
        sys.exit(0)
