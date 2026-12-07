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

echo "--- lint no longer reports it (an unknown spelling already fails unknown-type) ---"
assert "lint --rules does not list it" "0" "$(python3 "$H/lint.py" --rules 2>&1 | grep -c '^type-drift')"
rm -rf "$(dirname "$DW")"

finish
