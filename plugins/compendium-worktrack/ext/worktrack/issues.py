#!/usr/bin/env python3
"""Mirror every initiative to a GitHub issue; the wiki is the source of truth (needs `gh`).

    issues.py ROOT --push [SLUG...]          show what syncing would change on GitHub
    issues.py ROOT --push --apply [SLUG...]  do it
    issues.py ROOT --enable | --disable      turn the automatic sync on or off in this clone
    issues.py ROOT --auto                    post-commit step: when on here and an initiative
                                             changed since the last sync, run --push --apply
                                             in the background and return
    issues.py ROOT                           fetch, cache and print the report
    issues.py ROOT --report                  the report from the cache (session start; no network)

Each initiative's hub is the first entry of its `issues:` frontmatter (owner/repo#12 or a full
URL). Board initiatives only (not `board: false`). A sync makes the hub match the page and changes
nothing else on GitHub:
  - an initiative with no issue, not done or parked and not `issue_exempt:`, gets one, and its
    ref is written back to `issues:` with wiki-fm;
  - title = the page title; the body block between the worktrack markers = status, next,
    done-when, waiting on, ask (text outside the markers is kept);
  - open while the initiative is not done or parked, closed once it is, reopened if it comes back;
  - labelled `initiative`, so every initiative is one GitHub search away.
GitHub never writes to the wiki: an edit made there inside the block is overwritten.

Where a new issue goes: the page's `issue_repo: owner/repo`, else `issue_sync.repo`, else the
GitHub remote of the first `repos:` entry checked out under `repos_root`; with none, the sync
reports the initiative and skips it. A public repo is never written unless the page says
`issue_public: true`. `issue_sync.status` ({"active": "In progress", ...}) also sets the issue's
GitHub Status where the repo defines it. The block lists the page's `prs:` and the GitHub PRs and issues it links (Deliverables), and
links matching the regexes in `issue_sync.links` (Links).

The report names drift a sync would fix, issues GitHub cannot find, open issues assigned to you
that no initiative lists, and the last background sync's failures.
The automatic sync is switched per clone (git config worktrack.issueSync), never in the
committed config, so a copy of the wiki cannot write to GitHub on its own.
Config (the "worktrack" block, all optional): "issue_sync": {"repo": "",
"label": "initiative", "settled": ["done", "parked"], "live": ["active"],
"unclaimed_query": "is:issue is:open assignee:@me", "legacy_markers": [["<begin>", "<end>"]],
"status": {}, "links": []}.
legacy_markers name another tool's block in an existing issue, replaced in place by this one.
An issue someone else opened is reported and never written to.
Cache, stamp, lock and log live in the git dir (worktrack-issues.*), never in the wiki.
"""
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import worktracklib as wl  # noqa: E402

REF = re.compile(r"(?:https://github\.com/)?([\w.-]+/[\w.-]+)(?:/issues/|#)(\d+)")
REMOTE = re.compile(r"github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?$")
BEGIN = "<!-- worktrack:begin (generated from the wiki initiative; edit the page, not this block) -->"
END = "<!-- worktrack:end -->"
STALE_DAYS = 2
LOCK_STALE = 1800
RETRY = 1800          # seconds before a failed background sync is tried again


def norm(ref):
    m = REF.search(ref or "")
    return f"{m.group(1)}#{m.group(2)}" if m else None


def settings(kb):
    cfg = wl.load_config(kb)
    s = cfg.get("issue_sync") or {}
    return {"live": set(s.get("live") or ["active"]),
            "settled": set(s.get("settled") or ["done", "parked"]),
            "query": s.get("unclaimed_query") or "is:issue is:open assignee:@me",
            "label": s.get("label", "initiative"), "repo": s.get("repo") or "",
            "repos_root": cfg.get("repos_root") or "",
            "legacy": [tuple(m) for m in s.get("legacy_markers") or [] if len(m) == 2],
            "status": dict(s.get("status") or {}),
            "links": [p for p in s.get("links") or [] if isinstance(p, str)]}


def state_file(kb, ext):
    gd = subprocess.run(["git", "-C", kb, "rev-parse", "--absolute-git-dir"],
                        capture_output=True, text=True).stdout.strip()
    return os.path.join(gd or os.path.join(kb, ".git"), f"worktrack-issues.{ext}")


def initiative_pages(kb):
    """Tracked and new (untracked, not ignored) pages: Stop runs before the commit."""
    out = subprocess.run(["git", "-c", "core.quotePath=false", "ls-files", "--cached", "--others",
                          "--exclude-standard", "initiatives/*.md"], cwd=kb, capture_output=True,
                         text=True, encoding="utf-8", errors="replace").stdout
    return sorted({f for f in out.splitlines() if f and os.path.basename(f) != "index.md"
                   and os.path.isfile(os.path.join(kb, f))})


def initiatives(kb):
    for f in initiative_pages(kb):
        text = wl.read(kb, f)
        fm = wl.fm_block(text)
        if wl.frontmatter_value(fm, "type") != "initiative" \
                or wl.frontmatter_value(fm, "board") == "false":
            continue
        val = lambda k: (wl.frontmatter_value(fm, k) or "").strip().strip("'\"")
        yield {"page": f, "slug": os.path.basename(f)[:-3], "status": val("assignment_status"),
               "title": val("title"), "next": val("next"), "verify": val("verify"),
               "waiting_on": val("waiting_on"), "ask": val("ask"),
               "issue_repo": val("issue_repo"), "repos": wl.fm_list(fm, "repos"),
               "public_ok": val("issue_public") == "true", "exempt": bool(val("issue_exempt")),
               "prs": [r for r in (norm(x.replace("/pull/", "/issues/")) for x in wl.fm_list(fm, "prs")) if r],
               "text": text,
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


def read_issues(refs, fields="state"):
    """{ref: {state, ...} or None when GitHub cannot find it}, 40 refs per query."""
    got = {}
    refs = sorted(set(refs))
    for k in range(0, len(refs), 40):
        chunk = refs[k:k + 40]
        body = " ".join(f'i{j}: resource(url:"https://github.com/{r.replace("#", "/issues/")}")'
                        f"{{ ... on Issue {{ {fields} }} }}" for j, r in enumerate(chunk))
        data = graphql("query{ " + body + " }")
        for j, r in enumerate(chunk):
            got[r] = data.get(f"i{j}") or None
    return got


# ---- the issue an initiative should have ----

GH_LINK = re.compile(r"https://github\.com/[\w.-]+/[\w.-]+/(?:pull|issues)/\d+")


def links(i, patterns=()):
    """(deliverables, other links): the page's prs: and every GitHub PR or issue it links,
    minus its own issues; then links matching issue_sync.links patterns, in page order."""
    seen = set(i["issues"])
    gh_refs = []
    for r in i["prs"] + [norm(u.replace("/pull/", "/issues/")) for u in GH_LINK.findall(i["text"])]:
        if r and r not in seen:
            seen.add(r)
            gh_refs.append(r)
    other = []
    for pat in patterns:
        for u in re.findall(pat, i["text"]):
            if u not in other:
                other.append(u)
    return gh_refs, other


def block(i, patterns=()):
    lines = [BEGIN, f"**Status:** {i['status'] or 'unknown'}"]
    for label, key in (("Next", "next"), ("Done when", "verify"), ("Waiting on", "waiting_on"),
                       ("Ask", "ask")):
        if i[key] and i[key] != "none":
            lines.append(f"**{label}:** {i[key]}")
    deliverables, other = links(i, patterns)
    for title, items in (("Related issues", i["issues"][1:]), ("Deliverables", deliverables),
                         ("Links", other)):
        if items:
            lines += ["", f"### {title}"] + [f"- {x}" for x in items]
    lines += ["", f"_Mirrored from the wiki initiative `{i['slug']}`; edits here are overwritten._",
              END]
    return "\n".join(lines)


def splice(body, new, legacy=()):
    """Replace this sync's block (or a block another tool left, by its markers) or append."""
    body = (body or "").replace("\r\n", "\n")
    for head, end in [(BEGIN.split(" (")[0], END), *legacy]:
        if head in body and end in body[body.index(head):]:
            a = body.index(head)
            b = body.index(end, a) + len(end)
            return body[:a] + new + body[b:]
    return (body.rstrip() + "\n\n" if body.strip() else "") + new


def title_of(i):
    return i["title"] or i["slug"]


def home_repo(kb, s, i):
    if i["issue_repo"] or s["repo"]:
        return i["issue_repo"] or s["repo"]
    if s["repos_root"]:
        for name in i["repos"]:
            d = os.path.join(os.path.expanduser(s["repos_root"]), name)
            url = subprocess.run(["git", "-C", d, "remote", "get-url", "origin"],
                                 capture_output=True, text=True).stdout.strip() \
                if os.path.isdir(d) else ""
            m = REMOTE.search(url)
            if m:
                return m.group(1)
    return ""


_PRIVATE = {}


def private(repo):
    if repo in _PRIVATE:
        return _PRIVATE[repo]
    owner, name = repo.split("/", 1)
    d = graphql('query{ repository(owner:"%s", name:"%s"){ isPrivate } }' % (owner, name))
    _PRIVATE[repo] = bool((d.get("repository") or {}).get("isPrivate"))
    return _PRIVATE[repo]


def issue_status(repo, n, want):
    """(issue id, wanted name, status id) when the issue's GitHub Status should change."""
    if not want:
        return None
    owner, name = repo.split("/", 1)
    d = graphql('query{ repository(owner:"%s", name:"%s"){ planningStatuses(first:20)'
                '{ nodes{ id name } } issue(number:%s){ id status{ name } } } }'
                % (owner, name, n))["repository"] or {}
    have = ((d.get("issue") or {}).get("status") or {}).get("name")
    ids = {x["name"]: x["id"] for x in (d.get("planningStatuses") or {}).get("nodes") or []}
    if have == want or want not in ids:
        return None
    return (d["issue"]["id"], want, ids[want])


# ---- sync ----

def sync(kb, slugs, apply, out=print):
    s = settings(kb)
    inits = [i for i in initiatives(kb) if not slugs or i["slug"] in slugs]
    have = read_issues([i["issues"][0] for i in inits if i["issues"]],
                       "state title body author{ login } repository{ isPrivate } "
                       "labels(first:50){ nodes{ name } }"
                       + (" status{ name }" if s["status"] else ""))
    me = graphql("query{ viewer{ login } }")["viewer"]["login"] if have else ""
    labelled, failed, changes = set(), [], 0

    def ensure_label(repo):
        if s["label"] and repo not in labelled:
            gh("label", "create", s["label"], "-R", repo, "--force", "--color", "5319e7",
               "--description", "Mirrored from a wiki initiative")
            labelled.add(repo)

    for i in inits:
        settled = i["status"] in s["settled"]
        try:
            if not i["issues"]:
                if settled or i["exempt"] or not i["status"]:
                    continue
                repo = home_repo(kb, s, i)
                if not repo:
                    out(f"{i['slug']}: no repo for a new issue (set issue_repo: on the page, "
                        "or issue_sync.repo)")
                    continue
                if not i["public_ok"] and not private(repo):
                    out(f"{i['slug']}: {repo} is public; no issue created (set issue_public: true "
                        "on the page to mirror it there)")
                    continue
                changes += 1
                if not apply:
                    out(f"{i['slug']}: would create an issue in {repo}: {title_of(i)}")
                    continue
                ensure_label(repo)
                args = ["issue", "create", "-R", repo, "--title", title_of(i), "--body-file", "-"]
                url = gh(*args, *(["--label", s["label"]] if s["label"] else []),
                         stdin=block(i, s["links"]) + "\n")
                ref = norm(url.strip().splitlines()[-1] if url.strip() else "")
                if not ref:
                    raise RuntimeError(f"gh issue create printed no issue URL: {url.strip()!r}")
                r = subprocess.run([sys.executable, os.path.join(kb, "bin", "wiki-fm"), "set",
                                    os.path.join(kb, i["page"]), f"issues=[{ref}]", "--root", kb],
                                   capture_output=True, text=True)
                if r.returncode:
                    raise RuntimeError(f"created {ref} but could not record it: "
                                       f"{(r.stderr or r.stdout).strip()}")
                status = issue_status(*ref.split("#"), s["status"].get(i["status"]))
                if status:
                    graphql('mutation{ setIssueStatus(input:{issueId:"%s", statusId:"%s"})'
                            '{ clientMutationId } }' % (status[0], status[2]))
                out(f"{i['slug']}: created {ref}" + (f", status {status[1]}" if status else ""))
                continue
            ref = i["issues"][0]
            repo, n = ref.split("#")
            cur = have.get(ref)
            if cur is None:
                out(f"{i['slug']}: {ref} not found on GitHub")
                failed.append(f"{i['slug']} ({ref} not found)")
                continue
            author = (cur.get("author") or {}).get("login")
            if author and author != me:
                out(f"{i['slug']}: {ref} was opened by {author}; left alone (list an issue "
                    "of yours first in issues: to mirror this initiative)")
                continue
            if not i["public_ok"] and not (cur.get("repository") or {}).get("isPrivate", True):
                out(f"{i['slug']}: {ref} is in a public repo; left alone (set issue_public: true "
                    "on the page to mirror it there)")
                continue
            body = splice(cur.get("body"), block(i, s["links"]), s["legacy"])
            todo = []
            if (cur.get("title") or "") != title_of(i):
                todo.append("title")
            if body != (cur.get("body") or "").replace("\r\n", "\n"):
                todo.append("body")
            names = {x.get("name") for x in (cur.get("labels") or {}).get("nodes") or []}
            if s["label"] and s["label"] not in names:
                todo.append("label")
            want = "CLOSED" if settled else "OPEN"
            if cur.get("state") != want:
                todo.append("close" if settled else "reopen")
            want_status = s["status"].get(i["status"])
            have_status = (cur.get("status") or {}).get("name")
            status = issue_status(repo, n, want_status) if want_status != have_status else None
            if status:
                todo.append(f"status {status[1]}")
            if not todo:
                continue
            changes += 1
            if not apply:
                out(f"{i['slug']}: {ref} would update {', '.join(todo)}")
                continue
            if {"title", "body", "label"} & set(todo):
                if "label" in todo:
                    ensure_label(repo)
                gh("issue", "edit", n, "-R", repo, "--title", title_of(i), "--body-file", "-",
                   *(["--add-label", s["label"]] if "label" in todo else []), stdin=body)
            if "close" in todo:
                gh("issue", "close", n, "-R", repo, "--reason", "completed"
                   if i["status"] == "done" else "not planned")
            if "reopen" in todo:
                gh("issue", "reopen", n, "-R", repo)
            if status:
                graphql('mutation{ setIssueStatus(input:{issueId:"%s", statusId:"%s"})'
                        '{ clientMutationId } }' % (status[0], status[2]))
            out(f"{i['slug']}: {ref} updated {', '.join(todo)}")
        except RuntimeError as e:
            out(f"{i['slug']}: FAILED: {e}")
            failed.append(f"{i['slug']} ({e})"[:200])
    if not changes and not failed:
        out("Issues: every initiative's issue matches the wiki")
    return failed


def fingerprint(kb):
    h = hashlib.sha1()
    for f in initiative_pages(kb):
        h.update(f.encode() + b"\0" + wl.read(kb, f).encode("utf-8", "replace") + b"\0")
    h.update(json.dumps(wl.load_config(kb).get("issue_sync") or {}, sort_keys=True).encode())
    return h.hexdigest()


def write_json(path, d):
    tmp = f"{path}.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(d, fh, indent=1)
    os.replace(tmp, path)


def read_json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return {}


def background(kb):
    """Run one sync now, under the lock; record its outcome in the cache and the stamp."""
    lock = state_file(kb, "lock")
    try:
        fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    except FileExistsError:
        if time.time() - os.path.getmtime(lock) < LOCK_STALE:
            return 0
        os.remove(lock)
        fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    os.write(fd, str(os.getpid()).encode()); os.close(fd)
    try:
        lines = []
        try:
            failed = sync(kb, set(), True, out=lines.append)
        except (RuntimeError, ValueError, KeyError) as e:
            failed = [str(e)[:200]]
        print("\n".join(lines))
        cache = state_file(kb, "json")
        d = read_json(cache)
        d["push"] = {"at": datetime.datetime.now().isoformat(timespec="minutes"),
                     "failed": failed}
        write_json(cache, d)
        with open(state_file(kb, "stamp"), "w", encoding="utf-8") as fh:
            fh.write(fingerprint(kb))         # after write-backs, so they do not retrigger
    finally:
        os.remove(lock)
    return 0


def enabled(kb):
    return subprocess.run(["git", "-C", kb, "config", "--bool", "worktrack.issueSync"],
                          capture_output=True, text=True).stdout.strip() == "true"


def auto(kb):
    if not enabled(kb):
        return 0
    push = read_json(state_file(kb, "json")).get("push") or {}
    try:
        retry = bool(push.get("failed")) and (datetime.datetime.now() - datetime.datetime
                                              .fromisoformat(push["at"])).total_seconds() > RETRY
    except (KeyError, ValueError):
        retry = False
    try:
        with open(state_file(kb, "stamp"), encoding="utf-8") as fh:
            if fh.read().strip() == fingerprint(kb) and not retry:
                return 0
    except OSError:
        pass
    log = open(state_file(kb, "log"), "a", encoding="utf-8")
    log.write(f"--- {datetime.datetime.now().isoformat(timespec='seconds')}\n"); log.flush()
    kw = {"creationflags": 0x00000008 | 0x00000200} if os.name == "nt" else {"start_new_session": True}
    subprocess.Popen([sys.executable, os.path.abspath(__file__), kb, "--background"],
                     stdin=subprocess.DEVNULL, stdout=log, stderr=log, close_fds=True, **kw)
    return 0


def fetch(kb):
    s = settings(kb)
    inits = list(initiatives(kb))
    listed = sorted({r for i in inits for r in i["issues"]})
    states = {r: (v or {}).get("state") or "MISSING" for r, v in read_issues(listed).items()}
    drift, missing = [], []
    for i in inits:
        hub = i["issues"][0] if i["issues"] else None
        if not hub:
            if i["status"] and i["status"] not in s["settled"] and not i["exempt"]:
                drift.append(f"{i['slug']} (no issue yet)")
            continue
        if states.get(hub) == "MISSING":
            missing.append(f"{i['slug']} ({hub} not found)")
        elif (states.get(hub) == "OPEN") == (i["status"] in s["settled"]):
            drift.append(f"{i['slug']} ({i['status']}, issue {states.get(hub).lower()})")
    search = "query($q:String!){ search(query:$q, type:ISSUE, first:100){ nodes{ ... on Issue { url title } } } }"
    mine = {norm(n.get("url")): n.get("title") for n in graphql(search, q=s["query"])["search"]["nodes"]}
    return {"checked_at": datetime.datetime.now().isoformat(timespec="minutes"),
            "drift": drift, "missing": missing,
            "unclaimed": [{"ref": r, "title": t} for r, t in sorted(mine.items())
                          if r and r not in set(listed)]}


def report(d):
    lines = []
    if d.get("drift"):
        lines.append("Issues: not yet on GitHub as the wiki says (worktrack issues --push --apply): "
                     + "; ".join(d["drift"][:8]) + (" ..." if len(d["drift"]) > 8 else ""))
    if d.get("missing"):
        lines.append("Issues: GitHub cannot find: " + "; ".join(d["missing"]))
    if d.get("unclaimed"):
        refs = [x["ref"] for x in d["unclaimed"]]
        lines.append(f"Issues: {len(refs)} open issue(s) of yours no initiative lists: "
                     + ", ".join(refs[:6]) + (" ..." if len(refs) > 6 else ""))
    if (d.get("push") or {}).get("failed"):
        lines.append(f"Issues: the background sync at {d['push']['at']} failed: "
                     + "; ".join(d["push"]["failed"][:3]))
    return "\n".join(lines)


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    kb = wl.resolve_root(args[0] if args else None)
    cache = state_file(kb, "json")
    if "--auto" in argv:
        return auto(kb)
    if "--enable" in argv or "--disable" in argv:
        on = "--enable" in argv
        subprocess.run(["git", "-C", kb, "config", "--local", "worktrack.issueSync",
                        "true" if on else "false"], check=True)
        print(f"Issues: automatic sync {'on' if on else 'off'} in this clone"
              + (" (runs after each commit that changes an initiative)" if on else ""))
        return 0
    if "--background" in argv:
        return background(kb)
    if "--push" in argv:
        try:
            return 1 if sync(kb, set(args[1:]), "--apply" in argv) else 0
        except (RuntimeError, ValueError, KeyError) as e:
            print(f"worktrack issues: FAILED: {e}", file=sys.stderr)
            return 1
    if "--report" in argv:
        d = read_json(cache)
        if not d:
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
    if read_json(cache).get("push"):
        d["push"] = read_json(cache)["push"]
    write_json(cache, d)
    print(report(d) or "Issues: wiki and GitHub agree")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
