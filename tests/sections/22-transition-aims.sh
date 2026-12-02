#!/usr/bin/env bash
# transition rules (verify at done, active cap), list_fields, standing aims.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

# ==== transition rules, standing aims, the log guard, per-commit missed links ====
echo "--- transition rules: verify at done and the active cap, judged against HEAD ---"
TW="$(mktemp -d)/wiki"
mkdir -p "$TW"/{initiatives,hooks}
cp -r "$H"/* "$TW/hooks/" 2>/dev/null
chmod +x "$TW"/hooks/*.sh "$TW"/hooks/*.py "$TW/hooks/pre-commit" 2>/dev/null
cat > "$TW/wiki.config.json" <<'EOF'
{"initiative_schema": {"assignment_kind": ["self"],
  "assignment_status": ["planning", "active", "parked", "done"], "waiting_on": ["none"],
  "next_max_words": 8, "verify_max_words": 8,
  "required_at_status": {"done": ["verify"]}, "active_max": 1}}
EOF
mk() { # mk <slug> <status> [verify]
  printf -- '---\ntype: initiative\ntitle: %s\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: %s\nnext: ship it\nwaiting_on: none\n%s---\nbody\n' \
    "$1" "$2" "${3:+verify: $3
}" > "$TW/initiatives/$1.md"
}
mk a active; mk b planning; mk old-done done
wt_enable "$TW"
git -C "$TW" init -q; git -C "$TW" config user.name t; git -C "$TW" config user.email t@t
git -C "$TW" add -A && git -C "$TW" commit -qm init >/dev/null 2>&1
assert "a grandfathered done page without verify passes" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$TW" | tail -1)"
mk b done
out=$(python3 "$X/initiative-check.py" "$TW")
assert_contains "a page becoming done without verify fails" "INIT-FAIL initiatives/b.md verify: required when assignment_status becomes 'done'" "$out"
mk b done "tests green on main"
assert "with verify it passes" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$TW" | tail -1)"
git -C "$TW" add -A && git -C "$TW" commit -qm done >/dev/null 2>&1
FM="python3 $CORE/bin/wiki-fm"
out=$($FM set "$TW/initiatives/b.md" verify= 2>&1); rc=$?
assert "wiki-fm refuses to drop verify from a done page" "1" "$rc"
assert_contains "and says why" "cannot be removed while assignment_status is 'done'" "$out"
mk b done
out=$(python3 "$X/initiative-check.py" "$TW")
assert_contains "the gate catches a done page that lost its verify" "cannot be removed while assignment_status is 'done'" "$out"
mk b done "~"
assert_contains "a YAML null verify counts as removed" "cannot be removed" "$(python3 "$X/initiative-check.py" "$TW")"
git -C "$TW" checkout -q -- initiatives/b.md
echo "--- list_fields: a bare value in a list field is refused ---"
cp "$TW/wiki.config.json" "$TW/wiki.config.json.bak"
python3 - "$TW/wiki.config.json" <<'PY'
import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["initiative_schema"]["list_fields"]=["prs"]; json.dump(c,open(p,"w"))
PY
cp "$TW/initiatives/a.md" "$TW/a.md.bak"
out=$($FM set "$TW/initiatives/a.md" prs=org/repo#2 2>&1); rc=$?
assert "wiki-fm refuses a bare value in a list field" "1" "$rc"
assert_contains "and names the list form" 'must be a list such as ["org/repo#2"]' "$out"
$FM set "$TW/initiatives/a.md" 'prs=["org/repo#2"]' >/dev/null 2>&1
assert "a flow list passes" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$TW" | tail -1)"
$FM set "$TW/initiatives/a.md" 'prs=["org/repo#2", "org/repo#3 after #2"]' >/dev/null 2>&1
assert "a # inside a quoted list item is not a comment" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$TW" | tail -1)"
assert "nor malformed YAML to the linter" "" "$(python3 "$H/lint-core.py" "$TW" 2>&1 | grep 'BADYAML initiatives/a.md')"
printf -- '---\ntype: initiative\ntitle: c\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: planning\nnext: x\nwaiting_on: none\nprs:\n  - org/repo#3\n---\nbody\n' > "$TW/initiatives/c.md"
git -C "$TW" add initiatives/c.md
assert "a block list passes" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$TW" | tail -1)"
printf -- '---\ntype: initiative\ntitle: c\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: planning\nnext: x\nwaiting_on: none\nprs: org/repo#3\n---\nbody\n' > "$TW/initiatives/c.md"
assert_contains "the gate catches a bare value" "INIT-FAIL initiatives/c.md prs: must be a list" "$(python3 "$X/initiative-check.py" "$TW")"
git -C "$TW" rm -q --cached initiatives/c.md; rm "$TW/initiatives/c.md"; mv "$TW/a.md.bak" "$TW/initiatives/a.md"; mv "$TW/wiki.config.json.bak" "$TW/wiki.config.json"
mk c planning; git -C "$TW" add -A && git -C "$TW" commit -qm c >/dev/null 2>&1
mk c active
out=$(python3 "$X/initiative-check.py" "$TW")
assert_contains "activating over the cap fails the activating page" "INIT-FAIL initiatives/c.md assignment_status: activating makes 2 active > 1 cap" "$out"
assert "and only that page" "1" "$(printf '%s\n' "$out" | grep -c '^  INIT-FAIL ')"
mk a parked
assert "parking one frees the slot" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$TW" | tail -1)"
git -C "$TW" add -A && git -C "$TW" commit -qm swap >/dev/null 2>&1
out=$($FM set "$TW/initiatives/b.md" assignment_status=active 2>&1); rc=$?
assert "wiki-fm refuses a second activation" "1" "$rc"
assert_contains "with the count" "activating makes 2 active > 1 cap" "$out"
assert_contains "the board header shows the active count" "active 1/1" "$(python3 "$X/board.py" "$TW" 2>&1)"
printf -- '---\ntype: initiative\ntitle: d\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: active\nnext: ship it\nwaiting_on: none\nboard: false\n---\nbody\n' > "$TW/initiatives/d.md"
git -C "$TW" add -A && git -C "$TW" commit -qm offboard >/dev/null 2>&1
mk d active
assert_contains "joining the board already active counts as an activation" "INIT-FAIL initiatives/d.md assignment_status: activating makes 2 active > 1 cap" "$(python3 "$X/initiative-check.py" "$TW")"
git -C "$TW" checkout -q -- initiatives/d.md
git -C "$TW" mv initiatives/old-done.md initiatives/renamed-done.md
assert "a renamed grandfathered page still passes in index mode" "INIT-FAIL=0" "$(WIKI_CHECK_INDEX=1 python3 "$X/initiative-check.py" "$TW" | tail -1)"
rm -rf "$(dirname "$TW")"

echo "--- standing aims: grammar and carrier at commit, carrier state and review age at session start ---"
AW="$(mktemp -d)/wiki"
mkdir -p "$AW"/{initiatives,analyses,hooks}
cp -r "$H"/* "$AW/hooks/" 2>/dev/null
cat > "$AW/wiki.config.json" <<'EOF'
{"aims": {"file": "ROADMAP.md", "heading": "Standing aims"}, "reflect_nudge_days": 10,
 "initiative_schema": {"assignment_kind": ["self"], "assignment_status": ["active", "done"], "waiting_on": ["none"]}}
EOF
printf -- '---\ntype: index\ntitle: K\n---\nmap\n' > "$AW/KNOWLEDGE.md"
carrier() { printf -- '---\ntype: initiative\ntitle: Carrier\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: %s\nnext: go\nwaiting_on: none\n---\nx\n' "$1" > "$AW/initiatives/carrier.md"; }
carrier active
aims_file() { printf -- '---\ntype: roadmap\ntitle: R\n---\n## Standing aims\n%s\n\n## Other\n- not an aim line\n' "$1" > "$AW/ROADMAP.md"; }
L1='- aim:log-everything · 2026-01-01 · agents leave a trace · carried by: [Carrier](initiatives/carrier.md) · reviewed: 2026-01-01'
L2='- aim:voice · 2026-01-01 · dictation that works · carried by: none · reviewed: 2026-01-01'
aims_file "$L1
$L2"
wt_enable "$AW"
git -C "$AW" init -q; git -C "$AW" config user.name t; git -C "$AW" config user.email t@t
git -C "$AW" add -A && git -C "$AW" commit -qm init >/dev/null 2>&1
assert "well-formed aims pass" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$AW" | tail -1)"
aims_file "$L1
- aim:bad · 2026-01-01 · no carrier field"
assert_contains "a malformed aim line fails the gate" "INIT-FAIL ROADMAP.md aims: line does not parse" "$(python3 "$X/initiative-check.py" "$AW")"
aims_file "$L1
- aim:ghost · 2026-01-01 · points nowhere · carried by: [Nope](analyses/nope.md) · reviewed: 2026-01-01"
assert_contains "a carrier that is not an initiative page fails" "aim:ghost carrier analyses/nope.md is not an initiative page" "$(python3 "$X/initiative-check.py" "$AW")"
aims_file "$L1
$L1"
assert_contains "a duplicate live id fails" "aim:log-everything appears twice without 'superseded'" "$(python3 "$X/initiative-check.py" "$AW")"
aims_file "$L1 · superseded 2026-02-01
- aim:log-everything · 2026-02-01 · agents leave a trace, always · carried by: [Carrier](initiatives/carrier.md) · reviewed: 2026-02-01
$L2"
assert "a superseded line plus its successor passes" "INIT-FAIL=0" "$(python3 "$X/initiative-check.py" "$AW" | tail -1)"
carrier done
out=$(WIKI_ROOT="$AW" bash "$H/session-status.sh" 2>&1)
assert_contains "session start names an aim whose carrier is done" "aim:log-everything carrier is done" "$out"
assert_contains "and an aim whose review is overdue" "aim:voice unreviewed" "$out"
rm -rf "$(dirname "$AW")"

finish
