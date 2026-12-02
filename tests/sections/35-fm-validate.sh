#!/usr/bin/env bash
# wiki-fm through the fm-validate phase (hooks/ext.py fm_validate): extension updates merge
# under the user's own keys, a block refuses the write, a failing validator is skipped (never
# blocks), generated files refresh after the write without staging, and a core-only wiki
# gets no work-tracking fields. Also the worktrack validator itself.
# Sourced setup (tests/lib.sh) gives CORE, H, WT, X, wt_enable, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

FW="$(mktemp -d)/wiki"
mkdir -p "$FW"/{notes,.wiki/ext/demo,.wiki/ext/demo2}
printf -- '---\ntype: index\ntitle: K\n---\n[n](notes/n.md)\n' > "$FW/KNOWLEDGE.md"
printf -- '---\ntype: notes\ntitle: N\ntimestamp: 2026-01-01\nstatus: draft\n---\nbody\n' > "$FW/notes/n.md"
printf '{"extensions": ["demo", "demo2"]}\n' > "$FW/wiki.config.json"
git -C "$FW" init -q; git -C "$FW" config user.name t; git -C "$FW" config user.email t@t
git -C "$FW" add -A; git -C "$FW" commit -qm init
# demo: adds reviewed_by and a stamp, blocks status=bad, crashes on status=crash, prints junk on
# status=junk, returns a non-object "updates" on status=list; also regenerates gen.txt.
cat > "$FW/.wiki/ext/demo/ext.json" <<'EOF'
{"api": 1, "name": "demo", "phases": {
  "fm-validate": [{"run": "v.py"}],
  "pre-commit-generate": [{"run": "gen.py {root}", "outputs": ["gen.txt"]}]}}
EOF
cat > "$FW/.wiki/ext/demo/v.py" <<'EOF'
import json, sys
p = json.load(sys.stdin)
st = p["updates"].get("status")
if st == "crash":
    raise SystemExit(3)
if st == "junk":
    print("not json"); sys.exit()
if st == "list":
    print(json.dumps({"updates": ["x"]})); sys.exit()
if st == "badkey":
    print(json.dumps({"updates": {"a: b": "x"}})); sys.exit()
if st == "newline":
    print(json.dumps({"updates": {"note": "one\ntwo: injected"}})); sys.exit()
out = {"updates": {"reviewed_by": "demo", "stamp": "one"}}
if st == "bad":
    out["block"] = "  status: 'bad' is not allowed"
assert p["rel"] == "notes/n.md" and "status: draft" in p["old_fm"] and "generated:" in p["new_fm"]
print(json.dumps(out))
EOF
cat > "$FW/.wiki/ext/demo/gen.py" <<'EOF'
import os, sys
open(os.path.join(sys.argv[1], "gen.txt"), "w").write("generated\n")
EOF
# demo2 runs second: its "stamp" loses to demo's (discovery order), its "extra" lands.
printf '{"api": 1, "name": "demo2", "phases": {"fm-validate": [{"run": "v.py"}]}}\n' > "$FW/.wiki/ext/demo2/ext.json"
printf 'import json\nprint(json.dumps({"updates": {"stamp": "two", "extra": "yes"}}))\n' > "$FW/.wiki/ext/demo2/v.py"
fm() { python3 "$CORE/bin/wiki-fm" "$@" 2>&1; }
val() { python3 "$CORE/bin/wiki-fm" get "$FW/notes/n.md" "$1" | sed 's/^[^:]*: //'; }

out=$(fm set "$FW/notes/n.md" status=ok stamp=mine); rc=$?
assert "a validated edit writes" "0" "$rc"
assert "an extension's update lands" "demo" "$(val reviewed_by)"
assert "the user's own key wins over an extension's" "mine" "$(val stamp)"
assert "a later extension's new key lands" "yes" "$(val extra)"
assert_contains "generated.at is touched" "at: \"$(date -u +%Y-%m-%d)T" "$(val generated)"
assert "generated files refresh after the write" "generated" "$(cat "$FW/gen.txt" 2>/dev/null)"
assert "but are not staged" "" "$(git -C "$FW" diff --cached --name-only)"
rm -f "$FW/gen.txt"
fm set "$FW/notes/n.md" status=ok2 --no-board >/dev/null
assert "--no-board (alias of --no-generate) skips regeneration" "no" "$([ -f "$FW/gen.txt" ] && echo yes || echo no)"

before=$(cat "$FW/notes/n.md")
out=$(fm set "$FW/notes/n.md" status=bad); rc=$?
assert "a block refuses the edit" "1" "$rc"
assert_contains "and prints the extension's reason" "'bad' is not allowed" "$out"
assert "and writes nothing" "$before" "$(cat "$FW/notes/n.md")"
for mode in crash junk list badkey newline; do
  out=$(fm set "$FW/notes/n.md" status=$mode); rc=$?
  assert "a validator that fails ($mode) does not block" "0" "$rc"
  assert_contains "and is reported as skipped ($mode)" "validation skipped (extension demo failed" "$out"
  assert "the edit still lands ($mode)" "$mode" "$(val status)"
done
assert "a rejected update writes no injected field" "" "$(val two)"
fm set "$FW/notes/n.md" status=ok3 >/dev/null
assert "between extensions, the first to set a key wins" "one" "$(val stamp)"
assert "no temp file is left beside the page" "" "$(ls "$FW/notes" | grep wiki-fm || true)"
out=$(fm caps); rc=$?
assert "wiki-fm caps is a stub naming its new home" "2" "$rc"
assert_contains "the stub names worktrack caps" "worktrack caps" "$out"

echo "--- core only: no work-tracking fields ---"
CW="$(mktemp -d)/wiki"; mkdir -p "$CW/notes"
printf -- '---\ntype: index\ntitle: K\n---\n' > "$CW/KNOWLEDGE.md"
printf -- '---\ntype: notes\ntitle: N\nnext: a\n---\nb\n' > "$CW/notes/n.md"
python3 "$CORE/bin/wiki-fm" --root "$CW" set notes/n.md next=b >/dev/null 2>&1
assert_contains "a core-only wiki writes the field" "next: b" \
  "$(python3 "$CORE/bin/wiki-fm" get "$CW/notes/n.md" next)"
assert "setting next stamps nothing without the extension" "" \
  "$(python3 "$CORE/bin/wiki-fm" get "$CW/notes/n.md" next_set | sed 's/^[^:]*: //')"

echo "--- the worktrack validator ---"
VW="$(mktemp -d)/wiki"; mkdir -p "$VW/initiatives"
printf -- '---\ntype: index\ntitle: K\n---\n[i](initiatives/index.md)\n' > "$VW/KNOWLEDGE.md"
printf -- '- [A](a.md)\n' > "$VW/initiatives/index.md"
printf -- '---\ntype: state\ntitle: S\n---\n<!-- board:begin (generated by hooks/board.py from initiative frontmatter; do not edit) -->\n<!-- board:end -->\n' > "$VW/STATE.md"
printf -- '---\ntype: initiative\ntitle: A\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: active\nnext: go\nsummary: one two three four five six\n---\nx\n' > "$VW/initiatives/a.md"
printf '{"initiative_schema": {"assignment_kind": ["self"], "assignment_status": ["active", "done"], "next_max_words": 3, "summary_max_words": 3, "required_at_status": {"done": ["verify"]}}}\n' > "$VW/wiki.config.json"
wt_enable "$VW"
git -C "$VW" init -q; git -C "$VW" config user.name t; git -C "$VW" config user.email t@t
git -C "$VW" add -A; git -C "$VW" commit -qm init
vf() { python3 "$CORE/bin/wiki-fm" set "$VW/initiatives/a.md" "$@" 2>&1; }
out=$(vf next="one two three four"); rc=$?
assert "an over-cap next is refused" "1" "$rc"
assert_contains "naming the cap" "next: 4w > 3w cap" "$out"
out=$(vf next="ship it"); rc=$?
assert "a field already in violation but untouched does not block" "0" "$rc"
assert "a changed next stamps next_set" "$(date +%Y-%m-%d)" "$(python3 "$CORE/bin/wiki-fm" get "$VW/initiatives/a.md" next_set | sed 's/^[^:]*: //')"
vf next="ship it" >/dev/null
assert "the same next again stamps next_checked" "$(date +%Y-%m-%d)" "$(python3 "$CORE/bin/wiki-fm" get "$VW/initiatives/a.md" next_checked | sed 's/^[^:]*: //')"
out=$(vf summary="still six words in this one"); rc=$?
assert "touching a field in violation blocks" "1" "$rc"
out=$(vf assignment_status=done); rc=$?
assert "reaching done without verify is refused" "1" "$rc"
assert_contains "naming the transition rule" "required when assignment_status becomes 'done'" "$out"
out=$(vf assignment_status=done verify="tests pass" summary="three words here"); rc=$?
assert "with verify it lands" "0" "$rc"
assert "the board was regenerated by the extension" "yes" \
  "$(grep -q '^## Board (generated' "$VW/STATE.md" && echo yes || echo no)"

finish
