#!/usr/bin/env bash
# worktrack issues: the wiki mirrored to GitHub issues through a stub `gh` (create, title, body,
# label, close, reopen, ref written back), the background Stop sync, and the cached report.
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
c.setdefault("worktrack", {})["issue_sync"] = {"repo": "o/r"}
json.dump(c, open(p, "w"), indent=2)
PY
mk() { # mk <slug> <status> [issues-yaml]
  printf -- '---\ntype: initiative\ntitle: %s title\nassignment_kind: self\nassignment_status: %s\nnext: ship the %s step\nwaiting_on: none\n%s---\nBody.\n' \
    "$1" "$2" "$1" "${3:+issues: $3
}" > "$IW/initiatives/$1.md"
  printf -- '- [%s](%s.md)\n' "$1" "$1" >> "$IW/initiatives/index.md"
}
mk fresh active; mk live active '[o/r#1]'; mk shut done '[o/r#2]'; mk back active '[https://github.com/o/r/issues/3]'
mk gone parked '[o/r#9]'; mk old done
(cd "$IW" && python3 bin/wiki-commit -m fixtures --all >/dev/null 2>&1) || echo "fixture commit failed"

# The stub keeps issues in $T/gh/db.json and logs every write to $T/gh/writes.
mkdir -p "$T/bin" "$T/gh"
cat > "$T/gh/db.json" <<'J'
{"1": {"state": "OPEN", "title": "old title", "body": "Opening text.\r\n", "labels": []},
 "2": {"state": "OPEN", "title": "shut title", "body": "", "labels": []},
 "3": {"state": "CLOSED", "title": "back title", "body": "", "labels": ["initiative"]},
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
    if "search(" in q:
        nodes = [{"url": f"https://github.com/o/r/issues/{n}", "title": i["title"]} for n, i in db.items() if i["state"] == "OPEN"]
        print(json.dumps({"data": {"search": {"nodes": nodes}}}))
    else:
        out = {}
        for key, n in re.findall(r'(i\d+): resource\(url:"[^"]*/issues/(\d+)"\)', q):
            i = db.get(n)
            out[key] = None if i is None else {"state": i["state"], "title": i["title"], "body": i["body"],
                                               "labels": {"nodes": [{"name": x} for x in i["labels"]]}}
        print(json.dumps({"data": out}))
elif a[:2] == ["label", "create"]:
    log()
elif a[:2] == ["issue", "create"]:
    log(); n = str(max(int(k) for k in db) + 1)
    db[n] = {"state": "OPEN", "title": opt("--title"), "body": sys.stdin.read(), "labels": [x for x in [opt("--label")] if x]}
    save(); print(f"https://github.com/o/r/issues/{n}")
elif a[:2] == ["issue", "edit"]:
    log(); i = db[a[2]]; i["title"] = opt("--title") or i["title"]; i["body"] = sys.stdin.read()
    if opt("--add-label"): i["labels"].append(opt("--add-label"))
    save()
elif a[:2] in (["issue", "close"], ["issue", "reopen"]):
    log(); db[a[2]]["state"] = "CLOSED" if a[1] == "close" else "OPEN"; save()
else:
    sys.exit(f"stub gh: unexpected {a}")
PY
chmod +x "$T/bin/gh"
export GH_STUB="$T/gh"
GHR() { PATH="$T/bin:$PATH" WTC "$@"; }
db() { python3 -c 'import json,sys; i=json.load(open(sys.argv[1]))[sys.argv[2]]; print(i[sys.argv[3]])' "$T/gh/db.json" "$@"; }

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
assert "the cache is in the git dir, not the wiki" "" "$(git -C "$IW" status --porcelain)"
assert "the report reads it with no network" "$out" "$(WTC issues --report --root "$IW")"
assert_contains "session start shows it" "fresh (no issue yet)" \
  "$(printf '{"hook_event_name":"SessionStart","source":"startup"}' | python3 "$IW/hooks/ext.py" run session-context "$IW" 2>&1)"

echo "--- push: a dry run changes nothing; --apply makes GitHub match the wiki ---"
out=$(GHR issues --push --root "$IW")
assert_contains "the dry run names the issue it would create" "fresh: would create an issue in o/r: fresh title" "$out"
assert_contains "and each change it would make" "live: o/r#1 would update title, body, label" "$out"
assert "and writes nothing" "no" "$([ -e "$T/gh/writes" ] && echo yes || echo no)"
out=$(GHR issues --push --apply --root "$IW"); rc=$?
assert "a sync with an unfindable issue exits 1" "1" "$rc"
assert_contains "it creates the missing issue" "fresh: created o/r#8" "$out"
assert_contains "and records it on the page" "issues: [o/r#8]" "$(cat "$IW/initiatives/fresh.md")"
assert "the new issue carries the label" "['initiative']" "$(db 8 labels)"
assert "the title follows the page" "live title" "$(db 1 title)"
assert_contains "the body keeps its own text" "Opening text." "$(db 1 body)"
assert_contains "and gains the page's state" "**Next:** ship the live step" "$(db 1 body)"
assert "a done initiative's issue is closed" "CLOSED" "$(db 2 state)"
assert "an active initiative's closed issue is reopened" "OPEN" "$(db 3 state)"
assert "no issue is created for a settled initiative" "0" "$(grep -c 'old title' "$T/gh/db.json")"
assert_contains "the unfindable issue is reported" "gone: o/r#9 not found on GitHub" "$out"
sed -i.bak 's/ship the live step/ship the second step/' "$IW/initiatives/live.md"; rm -f "$IW/initiatives/live.md.bak"
GHR issues --push --apply --root "$IW" >/dev/null
assert "a second sync replaces the block, never stacks it" "1" "$(db 1 body | grep -c 'worktrack:begin')"
assert_contains "with the new state" "ship the second step" "$(db 1 body)"
: > "$T/gh/writes"
out=$(GHR issues --push --apply --root "$IW" live fresh); rc=$?
assert "a sync with nothing to change exits 0" "0" "$rc"
assert_contains "and says so" "every initiative's issue matches the wiki" "$out"
assert "and writes nothing" "" "$(cat "$T/gh/writes")"

echo "--- the Stop step syncs in the background, only when an initiative changed ---"
(cd "$IW" && python3 bin/wiki-commit -m "sync refs" --all >/dev/null 2>&1)
GD="$(git -C "$IW" rev-parse --absolute-git-dir)"
out=$(PATH="$T/bin:$PATH" python3 "$IW/.wiki/ext/worktrack/issues.py" "$IW" --auto)
assert "with auto off the step does nothing" "no" "$([ -e "$GD/worktrack-issues.log" ] && echo yes || echo no)"
python3 - "$IW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["worktrack"]["issue_sync"]["auto"] = True
json.dump(c, open(p, "w"), indent=2)
PY
mk later active
t0=$(python3 -c 'import time; print(time.time())')
PATH="$T/bin:$PATH" python3 "$IW/.wiki/ext/worktrack/issues.py" "$IW" --auto; rc=$?
t1=$(python3 -c 'import time; print(time.time())')
assert "the step returns at once" "yes" "$(python3 -c "print('yes' if $t1 - $t0 < 1.5 else 'no')")"
for _ in $(seq 1 50); do grep -q 'later' "$T/gh/db.json" 2>/dev/null && [ ! -e "$GD/worktrack-issues.lock" ] && break; sleep 0.2; done
assert_contains "the background sync created the new initiative's issue" "later title" "$(cat "$T/gh/db.json")"
assert_contains "and recorded it on the page" "issues: [o/r#" "$(cat "$IW/initiatives/later.md")"
: > "$T/gh/writes"; n0=$(grep -c -- '---' "$GD/worktrack-issues.log")
PATH="$T/bin:$PATH" python3 "$IW/.wiki/ext/worktrack/issues.py" "$IW" --auto
assert "unchanged initiatives start no second sync" "$n0" "$(grep -c -- '---' "$GD/worktrack-issues.log")"
out=$(WTC issues --report --root "$IW")
assert_contains "a failed background sync shows at session start" "background sync" "$out"

echo "--- without gh nothing changes and the last cache is kept ---"
out=$(PATH="/usr/bin:/bin" WTC issues --root "$IW"); rc=$?
assert "the fetch fails and says why" "1" "$rc"
assert "the last cache is kept" "1" "$(WTC issues --report --root "$IW" | grep -c 'o/r#7')"
rm -rf "$T"

finish
