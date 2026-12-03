#!/usr/bin/env bash
# worktrack issues: initiative/issue mismatches and unclaimed issues from a stub `gh`, the cached
# session-context report, and --push writing a generated block into the hub issue's body.
# Sourced setup (tests/lib.sh) gives CORE, WT, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"
WTC() { python3 "$WT/bin/worktrack" "$@" 2>&1; }

echo "--- issues: mismatch, unclaimed, cache, push ---"
T="$(mktemp -d)"; IW="$T/wiki"
python3 "$CORE/bin/wiki-scaffold" "$IW" >/dev/null 2>&1
git -C "$IW" init -q; git -C "$IW" config user.name t; git -C "$IW" config user.email t@t
git -C "$IW" config core.hooksPath hooks
git -C "$IW" add -A; git -C "$IW" commit -qm init >/dev/null 2>&1
WTC setup --stage --root "$IW" >/dev/null
python3 "$CORE/bin/wiki-vendor" --install "$IW" >/dev/null 2>&1
WTC setup --finish --root "$IW" >/dev/null
mk() { # mk <slug> <status> <issues-yaml>
  printf -- '---\ntype: initiative\ntitle: %s title\nassignment_kind: self\nassignment_status: %s\nnext: ship the %s step\nwaiting_on: none\nissues: %s\n---\nBody.\n' \
    "$1" "$2" "$1" "$3" > "$IW/initiatives/$1.md"
}
mk live active '[o/r#1]'; mk shut done '[o/r#2]'; mk stale active '[https://github.com/o/r/issues/3]'
mk gone parked '[o/r#9]'
git -C "$IW" add -A; git -C "$IW" commit -qm fixtures --no-verify

# The stub: issue states and bodies live in files under $T/gh; edits are recorded there too.
mkdir -p "$T/bin" "$T/gh"
printf '{"1": "OPEN", "2": "OPEN", "3": "CLOSED", "7": "OPEN"}' > "$T/gh/states.json"
printf 'Opening text.\r\n' > "$T/gh/body-1"
cat > "$T/bin/gh" <<'PY'
#!/usr/bin/env python3
import json, os, re, sys
d = os.environ["GH_STUB"]; a = sys.argv[1:]
states = json.load(open(f"{d}/states.json"))
if a[:2] == ["api", "graphql"]:
    q = a[a.index("-f") + 1]
    if "search(" in q:
        nodes = [{"url": f"https://github.com/o/r/issues/{n}", "title": f"t{n}"} for n, s in states.items() if s == "OPEN"]
        print(json.dumps({"data": {"search": {"nodes": nodes}}}))
    else:
        out = {}
        for key, n in re.findall(r'(i\d+): resource\(url:"[^"]*/issues/(\d+)"\)', q):
            out[key] = {"state": states[n]} if n in states else None
        print(json.dumps({"data": out}))
elif a[:2] == ["issue", "view"]:
    p = f"{d}/body-{a[2]}"
    print(json.dumps({"body": open(p, newline="").read() if os.path.exists(p) else ""}))
elif a[:2] == ["issue", "edit"]:
    open(f"{d}/body-{a[2]}", "w", newline="").write(sys.stdin.read())
    open(f"{d}/edits", "a").write(a[2] + "\n")
else:
    sys.exit(f"stub gh: unexpected {a}")
PY
chmod +x "$T/bin/gh"
GHR() { PATH="$T/bin:$PATH" GH_STUB="$T/gh" WTC "$@"; }

out=$(WTC issues --report --root "$IW"); rc=$?
assert "before a first fetch the report is silent" "0:" "$rc:$out"
out=$(GHR issues --root "$IW"); rc=$?
assert "a fetch succeeds" "0" "$rc"
assert_contains "a done initiative with an open issue is a mismatch" "shut (done but o/r#2 open)" "$out"
assert_contains "an active one whose issues are all closed is too" "stale (active but every issue is closed)" "$out"
assert_contains "an issue GitHub cannot find is named" "gone (o/r#9 not found)" "$out"
assert_contains "an open issue no initiative lists is unclaimed" "o/r#7" "$out"
assert "an issue an initiative lists is not unclaimed" "0" "$(printf '%s' "$out" | grep -c 'o/r#1[^0-9]\|o/r#1$')"
assert "the cache is in the git dir, not the wiki" "" "$(git -C "$IW" status --porcelain)"
assert "and the report reads it with no network" "$out" "$(WTC issues --report --root "$IW")"
assert_contains "session start shows it" "every issue is closed" \
  "$(printf '{"hook_event_name":"SessionStart","source":"startup"}' | python3 "$IW/hooks/ext.py" run session-context "$IW" 2>&1)"

out=$(GHR issues --push --root "$IW")
assert_contains "push without --apply shows the block" "o/r#1 would update" "$out"
assert "and writes nothing" "no" "$([ -e "$T/gh/edits" ] && echo yes || echo no)"
out=$(GHR issues --push --apply --root "$IW")
assert_contains "push --apply updates the live hub issue" "live: o/r#1 updated" "$out"
assert_contains "the body keeps its own text" "Opening text." "$(cat "$T/gh/body-1")"
assert_contains "and gains the page's state" "Next: ship the live step" "$(cat "$T/gh/body-1")"
assert "settled initiatives are not pushed by default" "0" "$(grep -c '^2$' "$T/gh/edits")"
sed -i.bak 's/ship the live step/ship the second step/' "$IW/initiatives/live.md"; rm -f "$IW/initiatives/live.md.bak"
GHR issues --push --apply --root "$IW" >/dev/null
assert "a second push replaces the block, never stacks it" "1" "$(grep -c 'worktrack:begin' "$T/gh/body-1")"
assert_contains "with the new state" "ship the second step" "$(cat "$T/gh/body-1")"
out=$(GHR issues --push --apply --root "$IW")
assert_contains "an unchanged page is left alone" "o/r#1 unchanged" "$out"
out=$(PATH="/usr/bin:/bin" WTC issues --root "$IW"); rc=$?
assert "with no gh the fetch fails and says why" "1" "$rc"
assert "and the last cache is kept" "1" "$(WTC issues --report --root "$IW" | grep -c 'o/r#7')"
rm -rf "$T"

finish
