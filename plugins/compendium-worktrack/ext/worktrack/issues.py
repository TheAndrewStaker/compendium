#!/usr/bin/env python3
"""Keep initiatives and their GitHub issues in step (needs the GitHub CLI, `gh`, logged in).

    issues.py ROOT                     fetch issue states, cache them, print the report
    issues.py ROOT --report            print the report from the cache (no network; the
                                       session-context step; silent until a first fetch)
    issues.py ROOT --push [SLUG...]    show what each live initiative's issue would get
    issues.py ROOT --push --apply ...  write it

An initiative lists its issues in frontmatter, `issues: [owner/repo#12, ...]` (a full issue URL
works too); the first is its hub. The wiki stays the source of truth: --push writes a block
generated from the page (status, next, done-when, waiting) into the hub issue's body between
markers, leaving the rest of the body alone. Nothing is ever opened, closed or labelled.

The report names
  mismatch    a settled initiative (done, parked) with an open issue, a live one (active)
              whose issues are all closed, and issues GitHub cannot find;
  unclaimed   open issues assigned to you that no initiative lists.
Config, all optional, in the "worktrack" block: "issue_sync": {"live": ["active"],
"settled": ["done", "parked"], "unclaimed_query": "is:issue is:open assignee:@me"}.
The cache lives in the git dir (worktrack-issues.json), never in the wiki.
"""
import datetime
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import worktracklib as wl  # noqa: E402

REF = re.compile(r"(?:https://github\.com/)?([\w.-]+/[\w.-]+)(?:/issues/|#)(\d+)")
BEGIN = "<!-- worktrack:begin (generated from the wiki initiative; edit the page, not this block) -->"
END = "<!-- worktrack:end -->"
STALE_DAYS = 2


def norm(ref):
    m = REF.search(ref or "")
    return f"{m.group(1)}#{m.group(2)}" if m else None


def settings(kb):
    s = wl.load_config(kb).get("issue_sync") or {}
    return (set(s.get("live") or ["active"]), set(s.get("settled") or ["done", "parked"]),
            s.get("unclaimed_query") or "is:issue is:open assignee:@me")


def cache_path(kb):
    gd = subprocess.run(["git", "-C", kb, "rev-parse", "--absolute-git-dir"],
                        capture_output=True, text=True).stdout.strip()
    return os.path.join(gd or os.path.join(kb, ".git"), "worktrack-issues.json")


def initiatives(kb):
    for f in wl.git_files(kb):
        if not f.startswith("initiatives/") or os.path.basename(f) == "index.md":
            continue
        fm = wl.fm_block(wl.read(kb, f))
        if wl.frontmatter_value(fm, "type") != "initiative":
            continue
        val = lambda k: (wl.frontmatter_value(fm, k) or "").strip().strip("'\"")
        yield {"page": f, "slug": os.path.basename(f)[:-3], "status": val("assignment_status"),
               "title": val("title"), "next": val("next"), "verify": val("verify"),
               "waiting_on": val("waiting_on"), "ask": val("ask"),
               "issues": [r for r in (norm(x) for x in wl.fm_list(fm, "issues")) if r]}


def gh(*args, stdin=None):
    try:
        out = subprocess.run(["gh", *args], input=stdin, capture_output=True, text=True,
                             encoding="utf-8", timeout=60)
    except FileNotFoundError:
        raise RuntimeError("the GitHub CLI (gh) is not installed")
    if out.returncode:
        raise RuntimeError(out.stderr.strip() or f"gh {args[0]} failed")
    return out.stdout


def graphql(query, **variables):
    args = ["api", "graphql", "-f", f"query={query}"]
    for k, v in variables.items():
        args += ["-F", f"{k}={v}"]
    return json.loads(gh(*args))["data"]


def fetch(kb):
    live, settled, query = settings(kb)
    inits = list(initiatives(kb))
    listed = sorted({r for i in inits for r in i["issues"]})
    states = {}
    for k in range(0, len(listed), 40):
        chunk = listed[k:k + 40]
        body = " ".join(f'i{j}: resource(url:"https://github.com/{r.replace("#", "/issues/")}")'
                        "{ ... on Issue { state } }" for j, r in enumerate(chunk))
        data = graphql("query{ " + body + " }")
        for j, r in enumerate(chunk):
            states[r] = (data.get(f"i{j}") or {}).get("state") or "MISSING"
    mismatch = []
    for i in inits:
        st = [states.get(r) for r in i["issues"]]
        if i["status"] in settled and "OPEN" in st:
            mismatch.append({"slug": i["slug"], "why": f"{i['status']} but " + ", ".join(
                r for r in i["issues"] if states.get(r) == "OPEN") + " open"})
        elif i["status"] in live and st and "OPEN" not in st:
            mismatch.append({"slug": i["slug"], "why": f"{i['status']} but every issue is closed"})
        mismatch += [{"slug": i["slug"], "why": f"{r} not found"}
                     for r in i["issues"] if states.get(r) == "MISSING"]
    search = "query($q:String!){ search(query:$q, type:ISSUE, first:100){ nodes{ ... on Issue { url title } } } }"
    mine = {norm(n.get("url")): n.get("title") for n in graphql(search, q=query)["search"]["nodes"]}
    return {"checked_at": datetime.datetime.now().isoformat(timespec="minutes"),
            "mismatch": mismatch,
            "unclaimed": [{"ref": r, "title": t} for r, t in sorted(mine.items())
                          if r and r not in set(listed)]}


def report(d):
    lines = []
    if d.get("mismatch"):
        lines.append("Issues: wiki and GitHub disagree: " + "; ".join(
            f"{m['slug']} ({m['why']})" for m in d["mismatch"]))
    if d.get("unclaimed"):
        refs = [x["ref"] for x in d["unclaimed"]]
        lines.append(f"Issues: {len(refs)} open issue(s) of yours no initiative lists: "
                     + ", ".join(refs[:6]) + (" ..." if len(refs) > 6 else ""))
    return "\n".join(lines)


def block(i):
    lines = [BEGIN, f"**{i['title'] or i['slug']}** · status: **{i['status'] or 'unknown'}**"]
    for label, key in (("Next", "next"), ("Done when", "verify"), ("Waiting on", "waiting_on"),
                       ("Ask", "ask")):
        if i[key] and i[key] != "none":
            lines.append(f"- {label}: {i[key]}")
    if len(i["issues"]) > 1:
        lines.append("- Related: " + ", ".join(i["issues"][1:]))
    lines += [f"\n_From the wiki initiative `{i['slug']}`._", END]
    return "\n".join(lines)


def splice(body, new):
    body = (body or "").replace("\r\n", "\n")
    head = BEGIN.split(" (")[0]
    if head in body and END in body:
        a = body.index(head)
        b = body.index(END, a) + len(END)
        return body[:a] + new + body[b:]
    return (body.rstrip() + "\n\n" if body.strip() else "") + new


def push(kb, slugs, apply):
    live, _, _ = settings(kb)
    rc = 0
    for i in initiatives(kb):
        if slugs and i["slug"] not in slugs or not slugs and i["status"] not in live:
            continue
        if not i["issues"]:
            if slugs:
                print(f"{i['slug']}: no issues: in its frontmatter")
            continue
        ref = i["issues"][0]
        repo, n = ref.split("#")
        try:
            old = json.loads(gh("issue", "view", n, "-R", repo, "--json", "body"))["body"] or ""
            new = splice(old, block(i))
            if new == old.replace("\r\n", "\n"):
                print(f"{i['slug']}: {ref} unchanged")
            elif not apply:
                print(f"{i['slug']}: {ref} would update\n{block(i)}")
            else:
                gh("issue", "edit", n, "-R", repo, "--body-file", "-", stdin=new)
                print(f"{i['slug']}: {ref} updated")
        except RuntimeError as e:
            print(f"{i['slug']}: {ref} FAILED: {e}")
            rc = 1
    return rc


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    kb = wl.resolve_root(args[0] if args else None)
    cache = cache_path(kb)
    if "--push" in argv:
        return push(kb, set(args[1:]), "--apply" in argv)
    if "--report" in argv:
        try:
            with open(cache, encoding="utf-8") as fh:
                d = json.load(fh)
        except (OSError, ValueError):
            return 0
        out = report(d)
        try:
            age = (datetime.datetime.now() - datetime.datetime.fromisoformat(d["checked_at"])).days
        except (KeyError, ValueError):
            age = 0
        if age > STALE_DAYS:
            out += ("\n" if out else "") + f"Issues: last checked {age}d ago (worktrack issues)"
        if out:
            print(out)
        return 0
    try:
        d = fetch(kb)
    except (RuntimeError, ValueError, KeyError) as e:   # network, auth, no gh: keep the old cache
        print(f"worktrack issues: FAILED: {e}", file=sys.stderr)
        return 1
    tmp = f"{cache}.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(d, fh, indent=1)
    os.replace(tmp, cache)
    print(report(d) or "Issues: wiki and GitHub agree")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
