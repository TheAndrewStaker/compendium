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

The sync reads the committed wiki (HEAD), never the working tree, and runs only in the main
checkout (not a linked worktree). Each initiative's hub is the first entry of its `issues:`
frontmatter (owner/repo#12 or a full URL). Board initiatives only (not `board: false`). A sync
makes the hub match the page and changes nothing else on GitHub:
  - an initiative with no issue, not done or parked and not `issue_exempt:`, gets one (or the
    issue an earlier run made for it, found by its receipt or a search), and its ref is written
    to `issues:` with wiki-fm when the page still lists none;
  - title = the page title; a pinned comment of yours (the block between the worktrack
    markers) = status, next, done-when, waiting on, ask, deliverables and links; the issue
    description is never written after creation, except once to move an older block out of it
    into the comment (text around it kept). Another comment already pinned stays pinned;
    the block comment then sits unpinned below it;
  - open while the initiative is not done or parked, closed once it is, reopened if it comes back;
  - labelled `initiative`, so every initiative is one GitHub search away.
GitHub never writes to the wiki: an edit made there inside the block is overwritten.

Skipped and reported, never guessed at: an `issues:` field holding anything but issue
references, two pages sharing one hub, a description whose markers are not exactly one begin
line followed by one end line, an issue whose author is unknown. Left alone and only printed: an
issue someone else opened, a public repo without `issue_public: true` on the page.

Where a new issue goes: the page's `issue_repo: owner/repo`, else `issue_sync.repo`, else the
GitHub remote of the first `repos:` entry checked out under `repos_root`. `issue_sync.status`
({"active": "In progress", ...}) also sets the issue's GitHub Status where the repo defines it.
The block lists the page's `prs:` and the GitHub PRs and issues it links (Deliverables), and
links matching the regexes in `issue_sync.links` (Links).

The report names drift a sync would fix, issues GitHub cannot find, open issues assigned to you
that no initiative lists, and the last background sync's failures and skips.
The automatic sync is switched per clone (git config worktrack.issueSync), never in the
committed config, so a copy of the wiki cannot write to GitHub on its own.
Config (the "worktrack" block, all optional): "issue_sync": {"repo": "",
"label": "initiative", "settled": ["done", "parked"], "live": ["active"],
"unclaimed_query": "is:issue is:open assignee:@me", "legacy_markers": [["<begin>", "<end>"]],
"status": {}, "links": []}.
legacy_markers name another tool's block in an existing issue, replaced in place by this one.
Cache, stamp, receipts, lock and log live in the git dir (worktrack-issues.*), never in the wiki.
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

REF = re.compile(r"(?:https://github\.com/)?([\w.-]+/[\w.-]+)(?:/issues/|#)(\d+)/?")
REMOTE = re.compile(r"github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?$")
REPO = re.compile(r"[\w.-]+/[\w.-]+")
BEGIN_HEAD = "<!-- worktrack:begin"
BEGIN = BEGIN_HEAD + " (generated from the wiki initiative; edit the page, not this block) -->"
BEGIN_LINE = re.compile(re.escape(BEGIN_HEAD) + r"(?: [\w./-]+)? \([^()<>]*\) -->")
END = "<!-- worktrack:end -->"
FOOTER = "_Mirrored from the wiki initiative `{}`; edits here are overwritten._"
STALE_DAYS = 2
RETRY = 1800          # seconds before a failed background sync is tried again
INTENT_WAIT = 600     # seconds a create with no recorded result blocks another create
PASSES = 20           # background passes under one lock while HEAD keeps moving
GIT_LOCAL_ENV = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX", "GIT_COMMON_DIR",
                 "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE")


_MEMO = {}


def memo(key, fn):
    if key not in _MEMO:
        _MEMO[key] = fn()
    return _MEMO[key]


class Skip(Exception):
    """A page or issue the sync will not touch until someone fixes it; reported, not retried."""


class LeftAlone(Skip):
    """Not ours to write (someone else's issue, a public repo): printed, never reported."""


def norm(ref):
    m = REF.fullmatch((ref or "").strip())
    return f"{m.group(1)}#{m.group(2)}" if m else None


def git(kb, *args, data=None):
    r = subprocess.run(["git", "-C", kb, *args], input=data, capture_output=True)
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None


def git_dirs(kb):
    out = git(kb, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir") or ""
    d = [os.path.realpath(x) for x in out.splitlines() if x]
    return (d + [os.path.join(kb, ".git")] * 2)[:2]


def primary(kb):
    gd, common = git_dirs(kb)
    return gd == common


def state_file(kb, ext):
    return os.path.join(git_dirs(kb)[1], f"worktrack-issues.{ext}")


# ---- the committed wiki: one commit per pass ----

_REV = ["HEAD"]


def pin(kb, rev=None):
    """Read every page, the config and the fingerprint from one commit (HEAD now, by SHA)."""
    _REV[0] = rev or (git(kb, "rev-parse", "--verify", "HEAD^{commit}") or "HEAD").strip()
    return _REV[0]


def wiki_id(kb):
    """A stable id for this wiki: its first commit, short."""
    return memo(("wid", kb), lambda: ((git(kb, "rev-list", "--max-parents=0", _REV[0]) or "")
                                      .split() or ["wiki"])[-1][:12])

def head_files(kb, paths):
    """{path: text} for each path in HEAD, read in one git call."""
    if not paths:
        return {}
    r = subprocess.run(["git", "-C", kb, "cat-file", "--batch"], capture_output=True,
                       input="".join(f"{_REV[0]}:{p}\n" for p in paths).encode())
    out, pos, got = r.stdout, 0, {}
    for p in paths:
        nl = out.index(b"\n", pos)
        head = out[pos:nl].split()
        pos = nl + 1
        if len(head) == 3 and head[1] == b"blob":
            n = int(head[2])
            got[p] = out[pos:pos + n].decode("utf-8", "replace").replace("\r\n", "\n")
            pos += n + 1
    return got


def initiative_pages(kb):
    out = git(kb, "-c", "core.quotePath=false", "ls-tree", "-r", "--name-only", _REV[0], "--",
              "initiatives") or ""
    return sorted(f for f in out.splitlines()
                  if f.endswith(".md") and os.path.basename(f) != "index.md")


def head_config(kb):
    try:
        cfg = json.loads(head_files(kb, ["wiki.config.json"]).get("wiki.config.json") or "{}")
    except ValueError:
        cfg = {}
    block = cfg.get("worktrack")
    if isinstance(block, dict):
        cfg.update(block)
    return cfg


def fingerprint(kb):
    out = git(kb, "ls-tree", _REV[0], "--", "initiatives", "wiki.config.json") or ""
    return hashlib.sha1(out.encode()).hexdigest()


def settings(kb):
    cfg = head_config(kb)
    s = cfg.get("issue_sync") or {}
    return {"live": set(s.get("live") or ["active"]),
            "settled": set(s.get("settled") or ["done", "parked"]),
            "query": s.get("unclaimed_query") or "is:issue is:open assignee:@me",
            "label": s.get("label", "initiative"), "repo": s.get("repo") or "",
            "repos_root": cfg.get("repos_root") or "",
            "legacy": [tuple(m) for m in s.get("legacy_markers") or [] if len(m) == 2],
            "status": dict(s.get("status") or {}),
            "links": [p for p in s.get("links") or [] if isinstance(p, str)]}


def ref_list(fm, key):
    """(refs, ok): ok is False when the field holds anything that is not an issue reference."""
    m = re.search(r"^" + re.escape(key) + r":[ \t]*(.*)$", fm, re.M)
    if not m:
        return [], True
    head = wl.strip_yaml_comment(m.group(1)).strip()
    items = []
    if head.startswith("["):
        if not head.endswith("]"):
            return [], False
        items = [x.strip().strip("'\"") for x in head[1:-1].split(",") if x.strip()]
    elif head and head not in wl.NULLISH:
        items = [head.strip("'\"")]
    else:
        for line in fm[m.end():].split("\n")[1:]:
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if not (line[:1].isspace() or line.startswith("-")):
                break
            item = re.match(r"^\s*-\s+(.*)$", wl.strip_yaml_comment(line))
            if not item:
                return [], False
            items.append(item.group(1).strip().strip("'\""))
    refs = [norm(x) for x in items]
    return [r for r in refs if r], all(refs)


def parse(f, text):
    fm = wl.fm_block(text)
    if wl.frontmatter_value(fm, "type") != "initiative" or wl.frontmatter_value(fm, "board") == "false":
        return None
    val = lambda k: (wl.frontmatter_value(fm, k) or "").strip().strip("'\"")  # noqa: E731
    issues, ok = ref_list(fm, "issues")
    return {"page": f, "slug": os.path.basename(f)[:-3], "status": val("assignment_status"),
            "title": val("title"), "next": val("next"), "verify": val("verify"),
            "waiting_on": val("waiting_on"), "ask": val("ask"),
            "issue_repo": val("issue_repo"), "repos": wl.fm_list(fm, "repos"),
            "public_ok": val("issue_public") == "true", "exempt": bool(val("issue_exempt")),
            "prs": [r for r in (norm(x.replace("/pull/", "/issues/")) for x in wl.fm_list(fm, "prs")) if r],
            "text": text, "issues": issues, "issues_ok": ok}


def initiatives(kb):
    pages = initiative_pages(kb)
    for f, text in sorted(head_files(kb, pages).items()):
        i = parse(f, text)
        if i:
            yield i


# ---- GitHub ----

def gh(*args, stdin=None):
    try:
        out = subprocess.run(["gh", *args], input=stdin, capture_output=True, text=True,
                             encoding="utf-8", timeout=60)
    except FileNotFoundError:
        raise RuntimeError("the GitHub CLI (gh) is not installed")
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"gh {args[0]} timed out")
    if out.returncode:
        raise RuntimeError(out.stderr.strip() or f"gh {args[0]} failed")
    return out.stdout


def graphql(query, **variables):
    args = ["api", "graphql", "-f", f"query={query}"]
    for k, v in variables.items():
        args += ["-F" if isinstance(v, int) else "-f", f"{k}={v}"]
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


def viewer():
    return memo("viewer", lambda: graphql("query{ viewer{ login } }")["viewer"]["login"])


def private(repo):
    owner, name = repo.split("/", 1)
    return memo(("private", repo), lambda: bool((graphql(
        'query($o:String!, $n:String!){ repository(owner:$o, name:$n){ isPrivate } }',
        o=owner, n=name).get("repository") or {}).get("isPrivate")))


def statuses(repo):
    """{status name: id} the repo defines; {} when it has none."""
    owner, name = repo.split("/", 1)
    return memo(("statuses", repo), lambda: {
        x["name"]: x["id"] for x in ((graphql(
            'query($o:String!, $n:String!){ repository(owner:$o, name:$n)'
            '{ planningStatuses(first:20){ nodes{ id name } } } }', o=owner, n=name)
            .get("repository") or {}).get("planningStatuses") or {}).get("nodes") or []})


def set_status(issue_id, status_id):
    graphql('mutation($i:ID!, $s:ID!){ setIssueStatus(input:{issueId:$i, statusId:$s})'
            '{ clientMutationId } }', i=issue_id, s=status_id)


def begin(wid=None, slug=None):
    tag = f" {wid}/{slug}" if wid and slug else ""
    return f"{BEGIN_HEAD}{tag} (generated from the wiki initiative; edit the page, not this block) -->"


def id_line(wid, slug):
    return f"<!-- worktrack:issue {wid}/{slug} -->"


def description(i):
    """A new issue's description: the owner's to edit; the state lives in the pinned comment."""
    return (f"Mirrored from the wiki initiative `{i['slug']}`; its current state is the pinned "
            f"comment below, kept in step with the wiki.\n\n{id_line(i.get('wid'), i['slug'])}\n")


def find_existing(repo, slug, wid):
    """An issue of yours in repo that this wiki made for this initiative."""
    q = f'repo:{repo} is:issue in:body "Mirrored from the wiki initiative" "{slug}"'
    nodes = graphql("query($q:String!){ search(query:$q, type:ISSUE, first:20)"
                    "{ nodes{ ... on Issue { url body author{ login } } } } }", q=q)["search"]["nodes"]
    for n in nodes:
        b = n.get("body") or ""
        if (id_line(wid, slug) in b or begin(wid, slug) in b) \
                and (n.get("author") or {}).get("login") == viewer():
            return norm(n.get("url"))
    return None


# ---- the issue an initiative should have ----

GH_LINK = re.compile(r"https://github\.com/[\w.-]+/[\w.-]+/(?:pull|issues)/\d+")


def safe(v):
    """Page text as it may appear in the block: no comment markers, no @mentions."""
    v = v.replace("<!--", "&lt;!--").replace("-->", "--&gt;")
    return re.sub(r"@(?=[\w-])", "@<!-- -->", v)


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
            if isinstance(u, str) and u not in other:
                other.append(u)
    return gh_refs, other


def block(i, patterns=()):
    lines = [begin(i.get("wid"), i["slug"]), f"**Status:** {safe(i['status'] or 'unknown')}"]
    for label, key in (("Next", "next"), ("Done when", "verify"), ("Waiting on", "waiting_on"),
                       ("Ask", "ask")):
        if i[key] and i[key] != "none":
            lines.append(f"**{label}:** {safe(i[key])}")
    deliverables, other = links(i, patterns)
    for title, items in (("Related issues", i["issues"][1:]), ("Deliverables", deliverables),
                         ("Links", other)):
        if items:
            lines += ["", f"### {title}"] + [f"- {safe(x)}" for x in items]
    lines += ["", FOOTER.format(i["slug"]), END]
    return "\n".join(lines)


def locate(body, legacy=()):
    """(text, start, end) of the one generated block in a body, or (text, None, None). This
    sync's block is a begin line and an end line, each a whole line; another tool's (legacy)
    block runs from its begin marker through its end marker. Anything but exactly one block
    raises Skip, so no text outside a block is ever cut."""
    text = (body or "").replace("\r\n", "\n")
    lines = text.split("\n")
    b = [k for k, ln in enumerate(lines) if BEGIN_LINE.fullmatch(ln.strip())]
    e = [k for k, ln in enumerate(lines) if ln.strip() == END]
    if b or e:
        if len(b) != 1 or len(e) != 1 or b[0] > e[0]:
            raise Skip(f"its description has {len(b)} worktrack begin and {len(e)} end marker "
                       "lines; make it one block (or none) by hand")
        start = sum(len(ln) + 1 for ln in lines[:b[0]])
        return text, start, sum(len(ln) + 1 for ln in lines[:e[0] + 1]) - 1
    for head, end in legacy:
        a = [m.start() for m in re.finditer(re.escape(head), text)]
        if not a:
            continue
        z = [m.end() for m in re.finditer(re.escape(end), text) if m.start() >= a[0] + len(head)]
        if len(a) != 1 or len(z) != 1:
            raise Skip(f"its description has {len(a)} '{head}' and {len(z)} '{end}' markers; "
                       "make it one block (or none) by hand")
        return text, a[0], z[0]
    return text, None, None


def splice(body, new, legacy=()):
    """Replace the one block or append it."""
    text, a, z = locate(body, legacy)
    if a is None:
        return (text.rstrip() + "\n\n" if text.strip() else "") + new
    return text[:a] + new + text[z:]


def strip_block(body, legacy=()):
    """The body without its generated block (unchanged when it has none)."""
    text, a, z = locate(body, legacy)
    if a is None:
        return text
    return re.sub(r"\n{3,}", "\n\n", text[:a].rstrip("\n") + "\n\n" + text[z:].lstrip("\n")).strip("\n")


def ours(c):
    """A comment this sync wrote: yours, starting with a worktrack begin line."""
    first = ((c or {}).get("body") or "").replace("\r\n", "\n").split("\n")[0].strip()
    return bool(c) and (c.get("author") or {}).get("login") == viewer() \
        and bool(BEGIN_LINE.fullmatch(first))


def find_comment(repo, n):
    owner, name = repo.split("/", 1)
    d = graphql('query($o:String!, $r:String!, $n:Int!){ repository(owner:$o, name:$r)'
                '{ issue(number:$n){ comments(last:100){ nodes{ id body isPinned '
                'author{ login } } } } } }', o=owner, r=name, n=n)
    nodes = ((((d.get("repository") or {}).get("issue") or {}).get("comments") or {})
             .get("nodes") or [])
    return next((c for c in nodes if ours(c)), None)


def add_comment(subject_id, body):
    return graphql('mutation($s:ID!, $b:String!){ addComment(input:{subjectId:$s, body:$b})'
                   '{ commentEdge{ node{ id } } } }', s=subject_id, b=body
                   )["addComment"]["commentEdge"]["node"]["id"]


def update_comment(cid, body):
    graphql('mutation($i:ID!, $b:String!){ updateIssueComment(input:{id:$i, body:$b})'
            '{ clientMutationId } }', i=cid, b=body)


def pin_comment(cid):
    graphql('mutation($i:ID!){ pinIssueComment(input:{issueCommentId:$i}){ clientMutationId } }',
            i=cid)


def title_of(i):
    return i["title"] or i["slug"]


def home_repo(s, i):
    repo = i["issue_repo"] or s["repo"]
    if not repo and s["repos_root"]:
        for name in i["repos"]:
            d = os.path.join(os.path.expanduser(s["repos_root"]), name)
            url = (git(d, "remote", "get-url", "origin") or "").strip() if os.path.isdir(d) else ""
            m = REMOTE.search(url)
            if m:
                repo = m.group(1)
                break
    if repo and not REPO.fullmatch(repo):
        raise Skip(f"'{repo}' is not owner/repo")
    return repo


# ---- sync ----

def write_back(kb, i, ref):
    """Record ref in the page's issues: when the page (working tree) still lists none."""
    path = os.path.join(kb, i["page"])
    try:
        text = open(path, encoding="utf-8").read()
    except OSError:
        raise Skip(f"{ref} is its issue, but the page is gone; not recorded")
    refs, ok = ref_list(wl.fm_block(text), "issues")
    if refs and refs[0] == ref:
        return False
    if refs or not ok:
        raise Skip(f"{ref} is its issue, but the page now lists {refs or 'something else'} in "
                   "issues:; not recorded, reconcile by hand")
    r = subprocess.run([sys.executable, os.path.join(kb, "bin", "wiki-fm"), "set", path,
                        f"issues=[{ref}]", "--if-unset", "issues", "--root", kb],
                       capture_output=True, text=True)
    if r.returncode == 3:
        raise Skip(f"{ref} is its issue, but issues: was set meanwhile; not recorded, "
                   "reconcile by hand")
    if r.returncode:
        raise RuntimeError(f"{ref} is its issue, but it could not be recorded on the page: "
                           f"{(r.stderr or r.stdout).strip()}")
    return True


def sync(kb, slugs, apply, out=print, beat=lambda: None):
    """(failed, skipped): failures are retried, skips wait for someone to fix them."""
    s = settings(kb)
    rfile = state_file(kb, "receipts")
    receipts = read_json(rfile)
    wid = wiki_id(kb)

    def receipt(slug):
        r = receipts.get(slug)
        return r if isinstance(r, dict) else ({"ref": r} if r else None)

    def keep(slug, r):
        if apply:
            if r is None:
                receipts.pop(slug, None)
            else:
                receipts[slug] = r
            write_json(rfile, receipts)

    every = list(initiatives(kb))
    for i in every:
        i["wid"] = wid
        r = receipt(i["slug"]) or {}
        if r.get("ref") and i["issues"] and i["issues"][0].lower() == r["ref"].lower():
            keep(i["slug"], None)
        elif r.get("ref") and not i["issues"] and i["issues_ok"]:
            i["issues"], i["pending"] = [r["ref"]], True
    inits = [i for i in every if not slugs or i["slug"] in slugs]
    have = read_issues([i["issues"][0] for i in every if i["issues"]],
                       "id state title body author{ login } repository{ isPrivate } "
                       "pinnedIssueComment{ issueComment{ id body author{ login } } } "
                       "labels(first:50){ nodes{ name } }"
                       + (" status{ name }" if s["status"] else ""))
    hubs = {}
    for i in every:
        if i["issues"]:
            key = (have.get(i["issues"][0]) or {}).get("id") or i["issues"][0].lower()
            hubs.setdefault(key, []).append(i["slug"])
    labelled, failed, skipped, changes = set(), [], [], 0

    def ensure_label(repo):
        if s["label"] and repo not in labelled:
            try:
                gh("label", "create", s["label"], "-R", repo, "--color", "5319e7",
                   "--description", "Mirrored from a wiki initiative")
            except RuntimeError as e:
                if "already exists" not in str(e):
                    raise
            labelled.add(repo)

    def status_change(repo, want, have_name):
        if not want or want == have_name:
            return None
        sid = statuses(repo).get(want)
        return (want, sid) if sid else None

    for i in inits:
        beat()
        settled = i["status"] in s["settled"]
        try:
            if not i["issues_ok"]:
                raise Skip("issues: holds something that is not an issue reference "
                           "(owner/repo#N or an issue URL); fix the page")
            if not i["issues"]:
                if settled or i["exempt"] or not i["status"]:
                    continue
                repo = home_repo(s, i)
                if not repo:
                    raise Skip("no repo for a new issue (set issue_repo: on the page, "
                               "or issue_sync.repo)")
                if not i["public_ok"] and not private(repo):
                    raise LeftAlone(f"{repo} is public; no issue created (set issue_public: true on "
                               "the page to mirror it there)")
                changes += 1
                if not apply:
                    out(f"{i['slug']}: would create an issue in {repo}: {title_of(i)}")
                    continue
                ref = find_existing(repo, i["slug"], wid)
                if ref:
                    keep(i["slug"], {"ref": ref, "repo": repo})
                    write_back(kb, i, ref)
                    out(f"{i['slug']}: found its issue {ref}; recorded it (the next sync updates it)")
                    continue
                intent = receipt(i["slug"]) or {}
                try:
                    age = time.time() - float(intent.get("at") or 0)
                except (TypeError, ValueError):
                    age = INTENT_WAIT
                if intent and not intent.get("ref") and age < INTENT_WAIT:
                    raise RuntimeError("an issue created at most "
                                       f"{INTENT_WAIT // 60} min ago may not be searchable yet; "
                                       "retried later")
                ensure_label(repo)
                keep(i["slug"], {"ref": None, "repo": repo, "at": time.time()})
                try:
                    url = gh("issue", "create", "-R", repo, "--title", title_of(i), "--body-file",
                             "-", *(["--label", s["label"]] if s["label"] else []),
                             stdin=description(i))
                except RuntimeError as e:
                    if "timed out" not in str(e):
                        keep(i["slug"], None)
                    raise
                ref = norm(url.strip().splitlines()[-1] if url.strip() else "")
                if not ref:
                    raise RuntimeError(f"gh issue create printed no issue URL: {url.strip()!r}")
                keep(i["slug"], {"ref": ref, "repo": repo})
                write_back(kb, i, ref)
                issue_id = read_issues([ref], "id")[ref]["id"]
                pin_comment(add_comment(issue_id, block(i, s["links"])))
                change = status_change(repo, s["status"].get(i["status"]), None)
                if change:
                    set_status(issue_id, change[1])
                out(f"{i['slug']}: created {ref}" + (f", status {change[0]}" if change else ""))
                continue
            ref = i["issues"][0]
            repo, n = ref.split("#")
            cur = have.get(ref)
            claim = hubs.get((cur or {}).get("id") or ref.lower(), [])
            if len(claim) > 1:
                raise Skip(f"{ref} is the hub of {', '.join(claim)}; give each its own issue")
            if cur is None:
                raise RuntimeError(f"{ref} not found on GitHub")
            if i.get("pending"):
                dest = home_repo(s, i)
                if dest and dest.lower() != repo.lower():
                    raise Skip(f"its receipt {ref} is in {repo}, but new issues now go to {dest}; "
                               "list or close it by hand")
            author = (cur.get("author") or {}).get("login")
            if author != viewer():
                raise (LeftAlone if author else Skip)(f"{ref} was opened by {author or 'an unknown account'}; left alone "
                           "(list an issue of yours first in issues: to mirror this initiative)")
            if not i["public_ok"] and not (cur.get("repository") or {}).get("isPrivate", False):
                raise LeftAlone(f"{ref} is in a public repo; left alone (set issue_public: true on the "
                           "page to mirror it there)")
            if i.get("pending") and apply:
                write_back(kb, i, ref)
            new = block(i, s["links"])
            todo = []
            if (cur.get("title") or "") != title_of(i):
                todo.append("title")
            desc = (cur.get("body") or "").replace("\r\n", "\n")
            if strip_block(desc, s["legacy"]) != desc:
                todo.append("description (block moved to a comment)")
            pinned = (cur.get("pinnedIssueComment") or {}).get("issueComment")
            mine = pinned if ours(pinned) else None
            if not mine:
                mine = find_comment(repo, int(n))
            if not mine or (mine.get("body") or "").replace("\r\n", "\n") != new:
                todo.append("comment")
            if mine and not pinned:
                todo.append("pin")
            names = {x.get("name") for x in (cur.get("labels") or {}).get("nodes") or []}
            if s["label"] and s["label"] not in names:
                todo.append("label")
            if cur.get("state") != ("CLOSED" if settled else "OPEN"):
                todo.append("close" if settled else "reopen")
            change = status_change(repo, s["status"].get(i["status"]),
                                   (cur.get("status") or {}).get("name"))
            if change:
                todo.append(f"status {change[0]}")
            if not todo:
                continue
            changes += 1
            if not apply:
                out(f"{i['slug']}: {ref} would update {', '.join(todo)}")
                continue
            args = []
            if "title" in todo:
                args += ["--title", title_of(i)]
            if "label" in todo:
                ensure_label(repo)
                args += ["--add-label", s["label"]]
            body = None
            if any(t.startswith("description") for t in todo):
                got = read_issues([ref], "body").get(ref)
                if got is None:
                    raise RuntimeError(f"{ref} could not be re-read before the edit")
                fresh = (got.get("body") or "").replace("\r\n", "\n")
                body = strip_block(fresh, s["legacy"])
                if body != fresh:
                    args += ["--body-file", "-"]
                else:
                    body = None
            if args:
                gh("issue", "edit", n, "-R", repo, *args, stdin=body)
            if "comment" in todo:
                if mine:
                    update_comment(mine["id"], new)
                else:
                    mine = {"id": add_comment(cur["id"], new)}
                    if not pinned:
                        todo.append("pin")
            if "pin" in todo:
                pin_comment(mine["id"])
            if "close" in todo:
                gh("issue", "close", n, "-R", repo, "--reason", "completed"
                   if i["status"] == "done" else "not planned")
            if "reopen" in todo:
                gh("issue", "reopen", n, "-R", repo)
            if change:
                set_status(cur["id"], change[1])
            out(f"{i['slug']}: {ref} updated {', '.join(todo)}")
        except LeftAlone as e:
            out(f"{i['slug']}: {e}")
        except Skip as e:
            out(f"{i['slug']}: {e}")
            skipped.append(f"{i['slug']} ({e})"[:200])
        except (RuntimeError, ValueError, KeyError, TypeError) as e:
            out(f"{i['slug']}: FAILED: {e}")
            failed.append(f"{i['slug']} ({e})"[:200])
    if not changes and not failed and not skipped:
        out("Issues: every initiative's issue matches the wiki")
    return failed, skipped


# ---- state, lock, trigger ----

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


def acquire(kb, wait=0.0):
    """The sync lock (an open file the OS holds for this process; exit releases it), or None
    when another sync still holds it after `wait` seconds."""
    fh, until = open(state_file(kb, "lock"), "a+"), time.time() + wait
    while True:
        try:
            if os.name == "nt":
                import msvcrt
                fh.seek(0)
                msvcrt.locking(fh.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fh
        except OSError:
            if time.time() >= until:
                fh.close()
                return None
            time.sleep(0.5)


def release(fh):
    if os.name == "nt":
        import msvcrt
        try:
            fh.seek(0)
            msvcrt.locking(fh.fileno(), msvcrt.LK_UNLCK, 1)
        except OSError:
            pass
    fh.close()


def run_locked(kb, slugs, apply, out, wait):
    lock = acquire(kb, wait)
    if not lock:
        return None
    try:
        pin(kb)
        return sync(kb, slugs, apply, out)
    finally:
        release(lock)


def background(kb):
    """Sync under the lock, pass after pass, until no commit landed during the last one; then,
    unlocked, start a fresh run if a commit landed in between (its own run found the lock)."""
    lock = acquire(kb, 0)
    if not lock:
        return 0
    try:
        for _ in range(PASSES):
            pin(kb)
            fp = fingerprint(kb)
            lines = []
            try:
                got = sync(kb, set(), True, lines.append)
            except (RuntimeError, ValueError, KeyError) as e:
                got = ([str(e)[:200]], [])
            print("\n".join(lines))
            cache = state_file(kb, "json")
            d = read_json(cache)
            d["push"] = {"at": datetime.datetime.now().isoformat(timespec="minutes"),
                         "failed": got[0], "skipped": got[1]}
            write_json(cache, d)
            with open(state_file(kb, "stamp"), "w", encoding="utf-8") as fh:
                fh.write(fp)
            pin(kb)
            if fingerprint(kb) == fp:
                break
    finally:
        release(lock)
    pin(kb)
    return auto(kb)


def enabled(kb):
    return (git(kb, "config", "--bool", "worktrack.issueSync") or "").strip() == "true"


def auto(kb):
    if not enabled(kb) or not primary(kb):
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
    log.write(f"--- {datetime.datetime.now().isoformat(timespec='seconds')}\n")
    log.flush()
    kw = ({"creationflags": 0x08000000 | 0x00000200} if os.name == "nt"
          else {"start_new_session": True})
    subprocess.Popen([sys.executable, os.path.abspath(__file__), kb, "--background"],
                     stdin=subprocess.DEVNULL, stdout=log, stderr=log, close_fds=True, **kw)
    return 0


def fetch(kb):
    s = settings(kb)
    inits = list(initiatives(kb))
    receipts = read_json(state_file(kb, "receipts"))
    receipts = {k: (v.get("ref") if isinstance(v, dict) else v) for k, v in receipts.items()}
    receipts = {k: v for k, v in receipts.items() if v}
    listed = sorted({r for i in inits for r in i["issues"]} | set(receipts.values()))
    states = {r: (v or {}).get("state") or "MISSING" for r, v in read_issues(listed).items()}
    drift, missing = [], []
    for i in inits:
        hub = i["issues"][0] if i["issues"] else receipts.get(i["slug"])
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
    push = d.get("push") or {}
    if push.get("failed"):
        lines.append(f"Issues: the background sync at {push['at']} failed: "
                     + "; ".join(push["failed"][:3]))
    if push.get("skipped"):
        lines.append(f"Issues: the background sync at {push['at']} skipped: "
                     + "; ".join(push["skipped"][:3])
                     + (" ..." if len(push["skipped"]) > 3 else ""))
    return "\n".join(lines)


def main(argv):
    for k in GIT_LOCAL_ENV:
        os.environ.pop(k, None)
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
        if "--apply" in argv and not primary(kb):
            print("worktrack issues: run --apply in the wiki's main checkout, not a linked "
                  "worktree", file=sys.stderr)
            return 1
        try:
            got = (run_locked(kb, set(args[1:]), True, print, 120) if "--apply" in argv
                   else (pin(kb), sync(kb, set(args[1:]), False))[1])
        except (RuntimeError, ValueError, KeyError) as e:
            print(f"worktrack issues: FAILED: {e}", file=sys.stderr)
            return 1
        if got is None:
            print("worktrack issues: another sync is still running; try again", file=sys.stderr)
            return 1
        return 1 if got[0] or got[1] else 0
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
        pin(kb)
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
