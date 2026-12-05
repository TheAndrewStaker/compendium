"""Test fixture extension: one step per phase (tests/sections/32-ext.sh, tests/live/).

Appends the phase to $DEMO_TRACE when set. A page containing "demo-bad" fails the check.
DEMO_HANG=<phase> makes that phase hang with a grandchild holding its pipes. A DEMO-BLOCK file
in the wiki root makes the stop step block.
"""
import json
import os
import subprocess
import sys
import time

phase, kb = sys.argv[1], sys.argv[2]
trace = os.environ.get("DEMO_TRACE")
if trace:
    with open(trace, "a", encoding="utf-8") as fh:
        fh.write({"pre-commit-generate": "generate"}.get(phase, phase) + "\n")
if os.environ.get("DEMO_HANG") == phase:
    subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    time.sleep(60)


def git(*args):
    return subprocess.run(["git", "-C", kb, *args], capture_output=True, text=True,
                          encoding="utf-8", errors="replace").stdout


def bad_pages():
    """Pages containing demo-bad: from git's index at the commit gate, else the working tree."""
    out = []
    if os.environ.get("WIKI_CHECK_INDEX") == "1":
        for rel in git("ls-files", "*.md").splitlines():
            if rel != "DEMO.md" and "demo-bad" in git("show", f":{rel}"):
                out.append(rel)
        return out
    for d, dirs, files in os.walk(kb):
        dirs[:] = [x for x in dirs if not x.startswith(".")]
        for f in files:
            if f.endswith(".md") and f != "DEMO.md":
                p = os.path.join(d, f)
                with open(p, encoding="utf-8", errors="replace") as fh:
                    if "demo-bad" in fh.read():
                        out.append(os.path.relpath(p, kb).replace(os.sep, "/"))
    return sorted(out)


if phase == "generate":
    with open(os.path.join(kb, "DEMO.md"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(f"demo pages: {len(bad_pages())}\n")
elif phase == "check":
    bad = bad_pages()
    for rel in bad:
        print(f"  DEMO-FAIL {rel} contains demo-bad")
    print(f"EXT demo fail={len(bad)} warn=0 pages={len(bad)}")
elif phase == "session-context":
    print(f"demo: {len(bad_pages())} page(s)")
elif phase == "subagent-context":
    payload = json.loads(sys.stdin.read() or "{}")
    print(f"demo subagent {payload.get('agent_type', '')} in {os.environ.get('WIKI_REPO', '')}")
elif phase == "stop":
    payload = json.loads(sys.stdin.read() or "{}")
    out = {"context": f"demo stop {payload.get('hook_event_name', '')}"}
    if os.path.exists(os.path.join(kb, "DEMO-BLOCK")):
        out["block"] = "demo block"
    print(json.dumps(out))
