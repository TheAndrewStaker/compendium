#!/usr/bin/env bash
# TYPE-DRIFT (plan V4): two spellings of one type across the wiki. Per-type rules key on the exact
# string, so `type_requirements` keyed on `notes` silently skips every page typed `note`; on the home
# wiki that was 10 pages. Advisory, budget `type_drift`.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

DW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$DW" --owner Tester >/dev/null
git -C "$DW" init -q; git -C "$DW" config user.name t; git -C "$DW" config user.email t@t
page() { mkdir -p "$DW/$(dirname "$1")"; printf -- '---\ntype: %s\ntitle: %s\ndescription: A test page.\n---\nbody\n' "$2" "$1" > "$DW/$1"; }
page notes/a.md note; page notes/b.md note; page notes/c.md notes
page decisions/d1.md decision-log; page decisions/d2.md decision-log; page decisions/d3.md decision
page concepts/k.md concept; page concepts/m.md concept-map
git -C "$DW" add -A; git -C "$DW" commit -qm seed --no-verify
V() { python3 "$H/vocab-check.py" "$DW"; }

echo "--- the drift and which spelling to keep ---"
assert_contains "the declared type wins, though rarer" "TYPE-DRIFT note -> notes (2 pages" "$(V)"
assert_contains "and the line says why it matters" "per-type rules use it" "$(V | grep 'TYPE-DRIFT note ')"
assert_contains "a bare head of a hyphenated type, commoner one kept" "TYPE-DRIFT decision -> decision-log (1 page" "$(V)"
assert "concept / concept-map are two types, not drift" "0" "$(V | grep -c 'TYPE-DRIFT concept')"
assert "counted in pages" "3" "$(V | sed -n 's/.*type_drift=\([0-9]*\).*/\1/p')"

echo "--- negative control: a single-spelling wiki has no drift ---"
for f in notes/a.md notes/b.md; do page "$f" notes; done
page decisions/d3.md decision-log
assert "every page typed one way: no drift" "0" "$(V | grep -c 'TYPE-DRIFT note')"
assert "decision-log alone: none" "0" "$(V | grep -c 'TYPE-DRIFT decision')"
git -C "$DW" checkout -q -- .

echo "--- lint: advisory by default, a budget gates it ---"
# no other budget: the fixture pages are not indexed, which is not what this checks
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']={}; json.dump(c, open(p,'w'), indent=2)" "$DW/wiki.config.json"
out=$(bash "$H/lint.sh" "$DW" 2>&1); rc=$?
assert_contains "lint's summary carries the count" "type-drift:3" "$out"
assert "advisory: lint passes" "0" "$rc"
python3 - "$DW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p, encoding="utf-8"))
c.setdefault("advisory_budgets", {})["type_drift"] = 0
json.dump(c, open(p, "w", encoding="utf-8"), indent=2)
PY
out=$(bash "$H/lint.sh" "$DW" 2>&1); rc=$?
assert "type_drift budget 0 fails lint" "1" "$rc"
assert_contains "naming the spelling" "TYPE-DRIFT note -> notes" "$out"
assert_contains "lint --rules lists it" "type-drift" "$(python3 "$H/lint.py" --rules 2>&1)"
rm -rf "$(dirname "$DW")"

finish
