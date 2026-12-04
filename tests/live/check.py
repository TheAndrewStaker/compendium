"""Checks for run.sh: each one can fail. Usage: python check.py <out> <wiki>"""
import collections
import json
import os
import subprocess
import sys

out, wiki = sys.argv[1], sys.argv[2]
ok = bad = 0


def check(label, cond, detail=""):
    global ok, bad
    if cond:
        ok += 1
        print(f"PASS  {label}")
    else:
        bad += 1
        print(f"FAIL  {label}  {detail}")


def events(name):
    p = os.path.join(out, name + ".ndjson")
    evs = []
    for line in open(p, encoding="utf-8", errors="replace") if os.path.exists(p) else []:
        try:
            evs.append(json.loads(line))
        except ValueError:
            pass
    return evs


def text_of(evs):
    return "\n".join(json.dumps(e, ensure_ascii=False) for e in evs)


def result(evs):
    r = [e for e in evs if e.get("type") == "result"]
    return r[-1] if r else {}


def git(*a):
    return subprocess.run(["git", "-C", wiki, *a], capture_output=True, text=True,
                          encoding="utf-8", errors="replace").stdout


def kinds(evs):
    return collections.Counter(f"{e.get('type')}/{e.get('subtype', '')}" for e in evs)


for name in ("s1", "s2", "s3"):
    evs = events(name)
    r = result(evs)
    print(f"--- {name}: {len(evs)} events, turns={r.get('num_turns')}, "
          f"cost=${r.get('total_cost_usd', 0):.4f}, {r.get('duration_ms', 0) / 1000:.0f}s; {dict(kinds(evs))}")

# s1: SessionStart context reached the model, including the extension's session-context line.
def first_text(evs):
    for e in evs:
        if e.get("type") == "assistant":
            for c in e["message"].get("content", []):
                if c.get("type") == "text" and c.get("text", "").strip():
                    return c["text"]
    return ""


s1 = first_text(events("s1"))
# The demo's stop step always returns context, so one extra model turn is expected here (the
# ext.py contract now says so); recorded, not asserted.
print(f"--- s1 turns (stop context costs one): {result(events('s1')).get('num_turns')}")
check("s1 the session-start context reached the model (wiki root)", "sandbox wiki" in s1, repr(s1[:200]))
check("s1 the extension's session-context line reached it", "demo: 0" in s1, repr(s1[:200]))

# s2: the Stop gate refused the broken link, the agent was told and fixed it, the page committed.
t2 = text_of(events("s2"))
check("s2 the gate's refusal reached the agent (the broken link is named)",
      "e2e-beta" in t2 and ("BROKEN" in t2 or "broken" in t2), "")
log = git("log", "--format=%s", "--name-only")
check("s2 the page was auto-committed", "concepts/e2e-alpha.md" in log, log[:300])

# s3: the extension's check failed closed, the agent was told, the marker is gone, committed.
t3 = text_of(events("s3"))
check("s3 the extension's check failure reached the agent", "DEMO-FAIL" in t3, "")
gp = os.path.join(wiki, "concepts", "e2e-gamma.md")
body = open(gp, encoding="utf-8").read() if os.path.exists(gp) else ""
check("s3 the agent removed what the extension refused", body and "demo-bad" not in body, body[-200:])
check("s3 no committed version carries the refused marker",
      "demo-bad" not in git("log", "-p", "--", "concepts/"), "")
check("s3 the fixed page was committed", "concepts/e2e-gamma.md" in git("log", "--name-only", "--format="), "")

# Across runs: extension phases actually ran inside the real harness; the wiki ends clean.
trace = collections.Counter(open(os.path.join(out, "trace"), encoding="utf-8").read().split())
print(f"--- extension phases run: {dict(trace)}")
for ph in ("session-context", "stop", "generate", "check"):
    check(f"extension phase '{ph}' ran in the real harness", trace.get(ph, 0) > 0)
check("nothing left uncommitted", git("status", "--porcelain", "--", "*.md").strip() == "",
      git("status", "--porcelain"))
lint = subprocess.run([sys.executable, os.path.join(wiki, "hooks", "lint.py"), wiki],
                      capture_output=True, text=True, encoding="utf-8", errors="replace").stdout
check("the wiki lints clean at the end", lint.rstrip().endswith("advisory)") or "OK" in lint.splitlines()[-1],
      lint.splitlines()[-1] if lint else "")
print(f"--- log:\n{git('log', '--format=%h %s')}")
print(f"E2E PASS={ok} FAIL={bad}")
sys.exit(1 if bad else 0)
