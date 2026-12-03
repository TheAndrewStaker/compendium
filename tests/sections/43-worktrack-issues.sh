#!/usr/bin/env bash
# worktrack issues: the wiki mirrored to GitHub issues through a stub `gh` (create, title, body,
# label, close, reopen, ref written back), the post-commit background sync, the cached report,
# and the guards against duplicates and data loss.
# Sourced setup (tests/lib.sh) gives CORE, WT, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"
WTC() { python3 "$WT/bin/worktrack" "$@" 2>&1; }

T="$(mktemp -d)"; IW="$T/wiki"
python3 "$CORE/bin/wiki-scaffold" "$IW" >/dev/null 2>&1
git -C "$IW" init -q; git -C "$IW" config user.name t; git -C "$IW" config user.email t@t
git -C "$IW" config core.hooksPath hooks
git -C "$IW" add -A; git -C "$IW" commit -qm init >/dev/null 2>&1
WTC setup --stage --root "$IW" >/dev/null
python3 "$CORE/bin/wiki-vendor" --install "$IW" >/dev/null 2>&1
WTC setup --finish --root "$IW" >/dev/null
python3 - "$IW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c.setdefault("worktrack", {})["issue_sync"] = {"repo": "o/r", "legacy_markers": [["<!-- old:begin", "<!-- old:end -->"]],
                                               "status": {"active": "In progress"},
                                               "links": ["https://chat\\.example/t/\\d+"]}
json.dump(c, open(p, "w"), indent=2)
PY
mk() { # mk <slug> <status> [issues-yaml]
  printf -- '---\ntype: initiative\ntitle: %s title\nassignment_kind: self\nassignment_status: %s\nnext: ship the %s step\nwaiting_on: none\n%s---\nBody.\n' \
    "$1" "$2" "$1" "${3:+issues: $3
}" > "$IW/initiatives/$1.md"
  printf -- '- [%s](%s.md)\n' "$1" "$1" >> "$IW/initiatives/index.md"
}
mk fresh active; mk live active '[o/r#1]'; mk shut done '[o/r#2]'; mk back active '[https://github.com/o/r/issues/3]'
mk offboard active; sed -i.bak 's/^waiting_on: none$/waiting_on: none\nboard: false/' "$IW/initiatives/offboard.md"
mk exempt active; sed -i.bak 's/^waiting_on: none$/waiting_on: none\nissue_exempt: no code/' "$IW/initiatives/exempt.md"; rm -f "$IW"/initiatives/*.bak
mk gone parked '[o/r#9]'; mk old done; mk team active '[o/r#4]'; mk kept active '[o/r#5]'; mk pubhub active '[o/pub#6]'
printf -- '---\ntype: initiative\ntitle: elsewhere title\nassignment_kind: self\nassignment_status: active\nnext: x\nwaiting_on: none\nissue_repo: o/pub\n---\nB.\n' > "$IW/initiatives/elsewhere.md"
printf -- '- [elsewhere](elsewhere.md)\n' >> "$IW/initiatives/index.md"
sed -i.bak 's/^waiting_on: none$/waiting_on: none\nprs: [https:\/\/github.com\/o\/r\/pull\/40]/' "$IW/initiatives/live.md"; rm -f "$IW/initiatives/live.md.bak"
printf 'Shipped https://github.com/o/r/pull/41 and https://github.com/o/r/issues/1; thread https://chat.example/t/9.\n' >> "$IW/initiatives/live.md"
(cd "$IW" && python3 bin/wiki-commit -m fixtures --all >/dev/null 2>&1) || echo "fixture commit failed"

# The stub keeps issues in $T/gh/db.json and logs every write to $T/gh/writes.
mkdir -p "$T/bin" "$T/gh"
cat > "$T/gh/db.json" <<'J'
{"1": {"state": "OPEN", "title": "old title", "body": "Opening text.\r\n", "labels": []},
 "2": {"state": "OPEN", "title": "shut title", "body": "", "labels": []},
 "3": {"state": "CLOSED", "title": "back title", "body": "", "labels": ["initiative"]},
 "4": {"state": "OPEN", "title": "team title", "body": "", "labels": [], "author": "teammate"},
 "5": {"state": "OPEN", "title": "kept title", "body": "Intro.\n<!-- old:begin -->stale<!-- old:end -->\nOutro.", "labels": []},
 "6": {"state": "OPEN", "title": "pub title", "body": "", "labels": [], "public": true},
 "7": {"state": "OPEN", "title": "stray", "body": "", "labels": []}}
J
cat > "$T/bin/gh" <<'PY'
#!/usr/bin/env python3
import json, os, re, sys
d = os.environ["GH_STUB"]; a = sys.argv[1:]; p = f"{d}/db.json"; db = json.load(open(p))
def save(): json.dump(db, open(p, "w"))
def log(): open(f"{d}/writes", "a").write(" ".join(a[:3]) + "\n")
def opt(k): return a[a.index(k) + 1] if k in a else None
if a[:2] == ["api", "graphql"]:
    q = a[a.index("-f") + 1]
    v = dict(x.split("=", 1) for k, x in zip(a, a[1:]) if k in ("-f", "-F") and not x.startswith("query="))
    allc = [c for i in db.values() for c in i.get("comments", [])]
    if "addComment" in q:
        i = db[v["s"][1:]]; cs = i.setdefault("comments", [])
        cid = f"C{v['s'][1:]}_{len(cs)}"; cs.append({"id": cid, "body": v["b"], "author": "me", "pinned": False})
        open(f"{d}/writes", "a").write("comment add\n"); save()
        print(json.dumps({"data": {"addComment": {"commentEdge": {"node": {"id": cid}}}}}))
    elif "updateIssueComment" in q:
        next(c for c in allc if c["id"] == v["i"])["body"] = v["b"]
        open(f"{d}/writes", "a").write("comment edit\n"); save(); print(json.dumps({"data": {}}))
    elif "pinIssueComment" in q:
        for i in db.values():
            if any(c["id"] == v["i"] for c in i.get("comments", [])):
                for c in i["comments"]: c["pinned"] = c["id"] == v["i"]
        open(f"{d}/writes", "a").write("comment pin\n"); save(); print(json.dumps({"data": {}}))
    elif "comments(last:100)" in q:
        cs = db[v["n"]].get("comments", [])
        print(json.dumps({"data": {"repository": {"issue": {"comments": {"nodes": [
            {"id": c["id"], "body": c["body"], "isPinned": c["pinned"], "author": {"login": c["author"]}} for c in cs]}}}}}))
    elif "setIssueStatus" in q:
        open(f"{d}/writes", "a").write("status " + v["s"] + "\n")
        db[v["i"][1:]]["status"] = v["s"][1:]; save()
        print(json.dumps({"data": {}}))
    elif "planningStatuses" in q:
        print(json.dumps({"data": {"repository": {"planningStatuses": {"nodes": [{"id": "STodo", "name": "Todo"}, {"id": "SIn progress", "name": "In progress"}]}}}}))
    elif "isPrivate } }" in q and "resource(" not in q:
        print(json.dumps({"data": {"repository": {"isPrivate": v.get("n") != "pub"}}}))
    elif "viewer" in q:
        print(json.dumps({"data": {"viewer": {"login": "me"}}}))
    elif "search(" in q:
        open_only = "is:open" in v["q"]
        nodes = [{"url": f"https://github.com/o/r/issues/{n}", "title": i["title"], "body": i["body"],
                  "author": {"login": i.get("author", "me")}}
                 for n, i in db.items() if i["state"] == "OPEN" or not open_only]
        print(json.dumps({"data": {"search": {"nodes": nodes}}}))
    else:
        out = {}
        for key, n in re.findall(r'(i\d+): resource\(url:"[^"]*/issues/(\d+)"\)', q):
            i = db.get(n)
            out[key] = None if i is None else {"id": f"I{n}", "state": i["state"], "title": i["title"], "body": i["body"],
                                               "author": {"login": i.get("author", "me")} if i.get("author", "me") else None,
                                               "repository": {"isPrivate": not i.get("public")},
                                               "status": {"name": i["status"]} if i.get("status") else None,
                                               "pinnedIssueComment": next(({"issueComment": {"id": c["id"], "body": c["body"], "author": {"login": c["author"]}}}
                                                                           for c in i.get("comments", []) if c["pinned"]), None),
                                               "labels": {"nodes": [{"name": x} for x in i["labels"]]}}
        print(json.dumps({"data": out}))
elif a[:2] == ["label", "create"]:
    log()
elif a[:2] == ["issue", "create"]:
    log(); n = str(max(int(k) for k in db) + 1)
    db[n] = {"state": "OPEN", "title": opt("--title"), "body": sys.stdin.read(), "labels": [x for x in [opt("--label")] if x]}
    save(); print(f"https://github.com/o/r/issues/{n}")
elif a[:2] == ["issue", "edit"]:
    log(); i = db[a[2]]; i["title"] = opt("--title") or i["title"]
    if "--body-file" in a: i["body"] = sys.stdin.read()
    if opt("--add-label"): i["labels"].append(opt("--add-label"))
    save()
elif a[:2] in (["issue", "close"], ["issue", "reopen"]):
    log(); db[a[2]]["state"] = "CLOSED" if a[1] == "close" else "OPEN"; save()
else:
    sys.exit(f"stub gh: unexpected {a}")
PY
exe_stub "$T/bin/gh"
export GH_STUB="$T/gh"
GHR() { PATH="$(pathdir "$T/bin"):$PATH" WTC "$@"; }
db() { python3 -c 'import json,sys; i=json.load(open(sys.argv[1]))[sys.argv[2]]; print(i[sys.argv[3]])' "$T/gh/db.json" "$@"; }
cm() { python3 -c 'import json,sys; i=json.load(open(sys.argv[1]))[sys.argv[2]]; print("".join(c["body"] for c in i.get("comments", []) if c["pinned"]))' "$T/gh/db.json" "$1"; }
ncm() { python3 -c 'import json,sys; i=json.load(open(sys.argv[1]))[sys.argv[2]]; print(sum(c["body"].startswith("<!-- worktrack:begin") for c in i.get("comments", [])))' "$T/gh/db.json" "$1"; }

echo "--- the report: drift, missing, unclaimed, from a cache ---"
out=$(WTC issues --report --root "$IW"); rc=$?
assert "before a first fetch the report is silent" "0:" "$rc:$out"
out=$(GHR issues --root "$IW"); rc=$?
assert "a fetch succeeds" "0" "$rc"
assert_contains "an initiative with no issue is drift" "fresh (no issue yet)" "$out"
assert_contains "a done initiative with an open issue is drift" "shut (done, issue open)" "$out"
assert_contains "an active one with a closed issue is drift" "back (active, issue closed)" "$out"
assert_contains "an issue GitHub cannot find is named" "gone (o/r#9 not found)" "$out"
assert_contains "an open issue no initiative lists is unclaimed" "o/r#7" "$out"
assert "a settled initiative with no issue is not drift" "0" "$(printf '%s' "$out" | grep -c 'old (')"
assert "an off-board page is not mirrored" "0" "$(printf '%s' "$out" | grep -c 'offboard')"
assert "an exempt initiative is not drift" "0" "$(printf '%s' "$out" | grep -c 'exempt (')"
assert "the cache is in the git dir, not the wiki" "" "$(git -C "$IW" status --porcelain)"
assert "the report reads it with no network" "$out" "$(WTC issues --report --root "$IW")"
assert_contains "session start shows it" "fresh (no issue yet)" \
  "$(printf '{"hook_event_name":"SessionStart","source":"startup"}' | python3 "$IW/hooks/ext.py" run session-context "$IW" 2>&1)"

echo "--- push: a dry run changes nothing; --apply makes GitHub match the wiki ---"
out=$(GHR issues --push --root "$IW")
assert_contains "the dry run names the issue it would create" "fresh: would create an issue in o/r: fresh title" "$out"
assert_contains "and each change it would make" "live: o/r#1 would update title, comment, label" "$out"
assert "and writes nothing" "no" "$([ -e "$T/gh/writes" ] && echo yes || echo no)"
out=$(GHR issues --push --apply --root "$IW"); rc=$?
assert "a sync with an unfindable issue exits 1" "1" "$rc"
assert_contains "it creates the missing issue" "fresh: created o/r#8" "$out"
assert_contains "and records it on the page" "issues: [o/r#8]" "$(cat "$IW/initiatives/fresh.md")"
assert "the new issue carries the label" "['initiative']" "$(db 8 labels)"
assert "and gets its GitHub Status at once" "In progress" "$(db 8 status)"
assert_contains "its description names the initiative and this wiki" "<!-- worktrack:issue " "$(db 8 body)"
assert_contains "and its state is a pinned comment" "**Next:** ship the fresh step" "$(cm 8)"
assert "the title follows the page" "live title" "$(db 1 title)"
assert "the description is never written" "Opening text." "$(db 1 body | tr -d '\r')"
assert_contains "the page's state is a pinned comment" "**Next:** ship the live step" "$(cm 1)"
assert "a done initiative's issue is closed" "CLOSED" "$(db 2 state)"
assert "an active initiative's closed issue is reopened" "OPEN" "$(db 3 state)"
assert "no issue is created for a settled initiative" "0" "$(grep -c 'old title' "$T/gh/db.json")"
assert "nor for an off-board or exempt one" "0" "$(grep -c 'offboard title\|exempt title' "$T/gh/db.json")"
assert_contains "the unfindable issue is reported" "gone: FAILED: o/r#9 not found on GitHub" "$out"
assert_contains "an issue someone else opened is reported" "o/r#4 was opened by teammate; left alone" "$out"
assert "and never written to" "team title" "$(db 4 title)"
assert_contains "a hub in a public repo is left alone" "o/pub#6 is in a public repo; left alone" "$out"
assert "untouched" "pub title" "$(db 6 title)"
assert_contains "no issue is created in a public repo" "elsewhere: o/pub is public; no issue created" "$out"
assert_contains "the block lists the page's prs: as deliverables" "### Deliverables
- o/r#40" "$(cm 1)"
assert_contains "and the GitHub PRs its body links" "- o/r#41" "$(cm 1)"
assert_contains "and links matching issue_sync.links" "- https://chat.example/t/9" "$(cm 1)"
assert "but not its own issue" "0" "$(cm 1 | grep -c '^- o/r#1$')"
assert "the GitHub Status follows the mapping" "In progress" "$(db 1 status)"
assert "another tool's block moves out of the description, text kept" "Intro.|0|0|Outro." \
  "$(b=$(db 5 body); printf '%s|%s|%s|%s' "$(printf '%s' "$b" | head -1)" "$(printf '%s' "$b" | grep -c worktrack:begin)" "$(printf '%s' "$b" | grep -c 'old:begin')" "$(printf '%s' "$b" | tail -1)")"
assert_contains "into the pinned comment" "**Status:** active" "$(cm 5)"
sed -i.bak 's/ship the live step/ship the second step/' "$IW/initiatives/live.md"; rm -f "$IW/initiatives/live.md.bak"
(cd "$IW" && python3 bin/wiki-commit -m "second step" --all >/dev/null 2>&1)
GHR issues --push --apply --root "$IW" >/dev/null
assert "a second sync edits the comment, never adds one" "1" "$(ncm 1)"
assert_contains "with the new state" "ship the second step" "$(cm 1)"
: > "$T/gh/writes"
out=$(GHR issues --push --apply --root "$IW" live fresh); rc=$?
assert "a sync with nothing to change exits 0" "0" "$rc"
assert_contains "and says so" "every initiative's issue matches the wiki" "$out"
assert "and writes nothing" "" "$(cat "$T/gh/writes")"

echo "--- after a commit, the sync runs in the background, only when on here and an initiative changed ---"
GD="$(git -C "$IW" rev-parse --absolute-git-dir)"
# The sync's own lock (fcntl on POSIX, msvcrt on Windows): free means no sync is running.
LOCKPY='import sys; sys.path.insert(0, sys.argv[1]); import issues as I
f = I.acquire(sys.argv[2], 0)
print("held" if f else "busy", flush=True)
f and sys.argv[3:] and __import__("time").sleep(float(sys.argv[3]))
sys.exit(0 if f else 1)'
idle() { WIKI_ROOT="$IW" python3 -c "$LOCKPY" "$WT/ext/worktrack" "$IW" >/dev/null 2>&1; }
CM() { (cd "$IW" && PATH="$(pathdir "$T/bin"):$PATH" python3 bin/wiki-commit -m "$1" --all >/dev/null 2>&1); }
CM "sync refs"
assert "off by default: a commit starts no sync" "no" "$([ -e "$GD/worktrack-issues.log" ] && echo yes || echo no)"
assert_contains "--enable turns it on for this clone" "automatic sync on" "$(WTC issues --enable --root "$IW")"
assert "in local git config, not the committed config" "true:0" \
  "$(git -C "$IW" config --local worktrack.issueSync):$(grep -c issueSync "$IW/wiki.config.json")"
mk later active
CM "add later"
for _ in $(seq 1 50); do grep -q 'later' "$T/gh/db.json" 2>/dev/null && idle && break; sleep 0.2; done
assert_contains "the commit's post-commit hook created the new initiative's issue" "later title" "$(cat "$T/gh/db.json")"
assert_contains "and recorded it on the page" "issues: [o/r#" "$(cat "$IW/initiatives/later.md")"
CM "record later"
for _ in $(seq 1 50); do [ "$(grep -c -- '^---' "$GD/worktrack-issues.log")" = 2 ] && idle && break; sleep 0.2; done
n0=$(grep -c -- '^---' "$GD/worktrack-issues.log")
assert "committing the write-back syncs once more, creating nothing" "1" "$(grep -c 'later title' "$T/gh/db.json")"
printf 'notes\n' >> "$IW/notes/index.md" 2>/dev/null || printf 'x\n' > "$IW/notes/x.txt"
CM "unrelated"; sleep 0.5
assert "a commit that changes no initiative starts no sync" "$n0" "$(grep -c -- '^---' "$GD/worktrack-issues.log")"
out=$(WTC issues --report --root "$IW")
assert_contains "a failed background sync shows at session start" "background sync" "$out"
WTC issues --disable --root "$IW" >/dev/null
sed -i.bak 's/ship the later step/ship it now/' "$IW/initiatives/later.md"; rm -f "$IW/initiatives/later.md.bak"
CM "after disable"; sleep 0.5
assert "--disable stops it" "$n0" "$(grep -c -- '^---' "$GD/worktrack-issues.log")"

echo "--- hardening: HEAD only, markers, receipts, guards ---"
U() { WIKI_ROOT="$IW" python3 - "$WT/ext/worktrack" "$@" <<'UPY'
import sys; sys.path.insert(0, sys.argv[1]); import issues as I
B, E = I.BEGIN, I.END
def sk(body, legacy=()):
    try: return I.splice(body, "NEW", legacy)
    except I.Skip: return "SKIP"
t = sys.argv[2]
if t == "splice":
    print("|".join([
        sk(f"a\n{B}\nold\n{E}\nz"),
        sk(f"see the <!-- worktrack:begin marker\n{B}\nold\n{E}\nkeep"),
        sk(f"a\n{B}\nnotes I wrote"),
        sk(f"{B}\nx\n{E}\n{B}\ny\n{E}"),
        sk("a\n<!-- old:begin -->s\nb -->\nc -->", [("<!-- old:begin", "-->")]),
        sk("a\r\nb"),
        sk(f"{B} criteria I wrote\nx\n{E}"),
        sk("Intro.<!-- old:begin -->s<!-- old:end -->Outro.", [("<!-- old:begin", "<!-- old:end -->")]),
        sk(f"{I.begin('w1', 's')}\nx\n{E}")]).replace("\n", "/"))
elif t == "refs":
    print(I.ref_list("issues:\n  # hub first\n  - o/r#1 # mine\n  - https://github.com/o/r/issues/2\n", "issues"),
          I.ref_list("issues:\n  - TBD\n", "issues"), I.ref_list("issues: [https://github.com/o/r/pull/5]", "issues"),
          I.ref_list("issues: []", "issues"), I.norm("https://github.example.com/o/r/issues/77"),
          I.norm("https://gitlab.com/g/p/issues/3"))
elif t == "safe":
    i = {"slug": "s", "status": "active", "next": "end <!-- worktrack:end --> ping @alice", "verify": "",
         "waiting_on": "", "ask": "", "issues": [], "prs": [], "text": ""}
    b = I.block(i); print(I.splice(I.splice("x", b), b) == I.splice("x", b), "@alice" in b, b.count(E))
UPY
}
NDB() { python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$T/gh/db.json"; }
assert "splice: whole-line markers only (text after a begin refuses), inline legacy text kept, a tagged begin matched" \
  "a/NEW/z|see the <!-- worktrack:begin marker/NEW/keep|SKIP|SKIP|SKIP|a/b//NEW|SKIP|Intro.NEWOutro.|NEW" "$(U splice)"
assert "issues: comments are read, anything not an issue ref is flagged, URLs are anchored" \
  "(['o/r#1', 'o/r#2'], True) ([], False) ([], False) ([], True) None None" "$(U refs)"
assert "page text cannot close the block or mention anyone, and the block converges" "True False 1" "$(U safe)"

WTC issues --disable --root "$IW" >/dev/null
printf -- '---\ntype: initiative\ntitle: draft title\nassignment_kind: self\nassignment_status: active\nnext: x\nwaiting_on: none\n---\nB.\n' > "$IW/initiatives/draft.md"
out=$(GHR issues --push --root "$IW" draft)
assert "an uncommitted page is not synced" "0" "$(printf '%s' "$out" | grep -c 'would create')"
rm -f "$IW/initiatives/draft.md"
mk tbd active
python3 - "$IW/initiatives/tbd.md" <<'P2'
import sys; p = sys.argv[1]; s = open(p).read(); open(p, "w").write(s.replace("waiting_on: none\n", "waiting_on: none\nissues:\n  - TBD\n", 1))
P2
mk twin1 active '[o/r#7]'; mk twin2 active '[o/r#7]'; mk ghost active '[o/r#11]'; mk badrepo active
sed -i.bak 's/^waiting_on: none$/waiting_on: none\nissue_repo: noslash/' "$IW/initiatives/badrepo.md"; rm -f "$IW"/initiatives/*.bak
python3 - "$T/gh/db.json" <<'P2'
import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["11"] = {"state": "OPEN", "title": "t", "body": "", "labels": [], "author": ""}; json.dump(d, open(p, "w"))
P2
mk wb active
CM "hardening fixtures"
n=$(NDB)
mv "$IW/bin/wiki-fm" "$IW/bin/wiki-fm.real"; printf '#!/bin/sh\necho refused >&2; exit 1\n' > "$IW/bin/wiki-fm"
out=$(GHR issues --push --apply --root "$IW")
assert_contains "an unparseable issues: field is skipped, not created" "tbd: issues: holds something" "$out"
assert_contains "two pages sharing a hub are both skipped" "o/r#7 is the hub of twin1, twin2" "$out"
assert_contains "an issue with no known author is left alone" "o/r#11 was opened by an unknown account" "$out"
assert_contains "a bad issue_repo skips that page only" "badrepo: 'noslash' is not owner/repo" "$out"
assert_contains "a failed write-back is reported" "wb: FAILED" "$out"
assert "one issue created (for wb)" "$((n+1))" "$(NDB)"
GHR issues --push --apply --root "$IW" >/dev/null
assert "a retry after a failed write-back creates no second issue" "$((n+1))" "$(NDB)"
mv "$IW/bin/wiki-fm.real" "$IW/bin/wiki-fm"
rm -f "$GD/worktrack-issues.receipts"
out=$(GHR issues --push --apply --root "$IW" wb)
assert_contains "with the receipt gone, a search finds the issue made before" "wb: found its issue o/r#" "$out"
assert_contains "and records it" "issues: [o/r#" "$(cat "$IW/initiatives/wb.md")"
assert "still one issue" "$((n+1))" "$(NDB)"
git -C "$IW" worktree add -q "$T/wt" HEAD 2>/dev/null
out=$(GHR issues --push --apply --root "$T/wt" 2>&1); rc=$?
assert_contains "--apply is refused in a linked worktree" "1:worktrack issues: run --apply in the wiki's main checkout" "$rc:$out"
git -C "$IW" worktree remove --force "$T/wt"

echo "--- second review: dry runs, case, receipts, lock ---"
mk caseA active '[o/r#7]'; mk caseB active '[O/R#7]'
rm -f "$IW/initiatives/twin1.md" "$IW/initiatives/twin2.md"; sed -i.bak '/twin[12]/d' "$IW/initiatives/index.md"; rm -f "$IW/initiatives/index.md.bak"
CM "case fixtures"
out=$(GHR issues --push --apply --root "$IW" caseA caseB)
assert_contains "one issue claimed in two spellings is a shared hub" "is the hub of caseA, caseB" "$out"
mk dry active; CM "dry fixture"
printf '{"other": {"ref": "o/r#2", "repo": "o/r"}}' > "$GD/worktrack-issues.receipts"
GHR issues --push --root "$IW" dry >/dev/null
assert "a dry run never writes receipts" '{"other": {"ref": "o/r#2", "repo": "o/r"}}' "$(cat "$GD/worktrack-issues.receipts")"
out=$(GHR issues --push --apply --root "$IW" dry)
WID=$(git -C "$IW" rev-list --max-parents=0 HEAD | cut -c1-12)
DRY=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print([k for k, v in d.items() if v["title"]=="dry title"][0])' "$T/gh/db.json")
assert_contains "the issue it creates carries this wiki's id in its description" "worktrack:issue $WID/dry " "$(db "$DRY" body)"
assert_contains "and in its comment's begin line" "worktrack:begin $WID/dry " "$(cm "$DRY")"
python3 - "$IW/initiatives/dry.md" <<'P2'
import sys; p = sys.argv[1]; s = open(p).read(); open(p, "w").write(s.replace("issues: [o/r#", "issues: []\nold: [o/r#", 1))
P2
printf -- '---\ntype: initiative\ntitle: x\nassignment_kind: self\nassignment_status: active\nnext: y\nwaiting_on: none\nissues: [o/r#3]\n---\n' > "$IW/initiatives/p.md"
out=$(cd "$IW" && python3 bin/wiki-fm set "$IW/initiatives/p.md" "issues=[o/r#4]" --if-unset issues --root "$IW" 2>&1); rc=$?
assert "wiki-fm --if-unset leaves a set field alone" "3:issues: [o/r#3]" "$rc:$(grep "^issues" "$IW/initiatives/p.md")"
L=$(WIKI_ROOT="$IW" python3 -c "$LOCKPY" "$WT/ext/worktrack" "$IW" 3 & sleep 1; WIKI_ROOT="$IW" python3 - "$WT/ext/worktrack" "$IW" <<'UPY'
import sys; sys.path.insert(0, sys.argv[1]); import issues as I
print("taken" if I.acquire(sys.argv[2], 0) else "busy")
UPY
wait)
assert_contains "the lock is held by the OS: a second taker is refused" "busy" "$L"

echo "--- without gh nothing changes and the last cache is kept ---"
# No gh on PATH. Git Bash keeps python3 and git outside /usr/bin, so keep their dirs there
# (neither holds gh on Windows; on macOS Homebrew's dir would, so only there).
nogh="/usr/bin:/bin"
command -v cygpath >/dev/null 2>&1 \
  && nogh="$(dirname "$(command -v python3)"):$(dirname "$(command -v git)"):$nogh"
out=$(PATH="$nogh" WTC issues --root "$IW"); rc=$?
assert "the fetch fails and says why" "1" "$rc"
assert "the last cache is kept" "1" "$(WTC issues --report --root "$IW" | grep -c 'o/r#7')"
rm -rf "$T"

finish
