#!/usr/bin/env bash
# Reflect: the scope moves on as pages are recorded "still holds"; --type and --cap; the nudge
# fires on change (pages changed since the last reflection), not on the clock; dates in sources
# are prose; the skill texts carry the holds, inline, no-subagent and wrap mini re-check steps.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- scope: longest-unchecked due pages first, and it moves on ---"
RW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$RW" >/dev/null
git -C "$RW" init -q; git -C "$RW" config user.name t; git -C "$RW" config user.email t@t
for i in 01 02 03 04 05 06 07 08; do
  printf -- '---\ntype: concept\ntitle: C%s\ngenerated: {by: "process:compendium", at: 2020-01-%s}\n---\nc%s links [index](index.md)\n' \
    "$i" "$i" "$i" > "$RW/concepts/c$i.md"
  printf -- '- [C%s](c%s.md)\n' "$i" "$i" >> "$RW/concepts/index.md"
done
printf -- '---\ntype: decision-log\ntitle: D\ngenerated: {by: "process:compendium", at: 2019-01-01}\n---\nd\n' > "$RW/decisions/d.md"
printf -- '---\ntype: entity\ntitle: E\ngenerated: {by: "process:compendium", at: 2019-06-01}\n---\ne\n' > "$RW/entities/e.md"
git -C "$RW" add -A; git -C "$RW" commit -qm seed --no-verify
S="python3 $H/reflect-scope.py"
first=$($S --cap 3 "$RW" | grep '^  ')
assert "the longest-unchecked due page comes first" "  entities/e.md" "$(printf '%s\n' "$first" | head -1)"
assert "a dated record is not a re-check candidate" "0" "$($S "$RW" | grep -c 'decisions/d.md')"
only=$($S --type concept --cap 3 "$RW" | grep '^  ')
assert "--type concept keeps only concepts" "3" "$(printf '%s\n' "$only" | grep -c 'concepts/')"
assert "--cap 3 caps the pass" "3" "$(printf '%s\n' "$only" | wc -l | tr -d ' ')"
for p in $(printf '%s\n' "$only" | tr -d ' '); do
  python3 "$CORE/bin/wiki-fm" set "$RW/$p" verified=now >/dev/null
done
next=$($S --type concept --cap 3 "$RW" | grep '^  ')
assert "after recording 'still holds' the next pass is disjoint" "0" \
  "$(printf '%s\n%s\n' "$only" "$next" | sort | uniq -d | wc -l | tr -d ' ')"
assert_contains "and reports how many remain due" "due a re-check" "$($S --type concept "$RW" | tail -1)"

echo "--- sources: a date or date range is prose, not a missing file ---"
python3 - "$H" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import wikilib
k = wikilib.citation_kind
assert k("2026-10-27/28") == "freetext", k("2026-10-27/28")
assert k("2026-07-22/2026-07-23") == "freetext"
assert k("2026-07-22") == "freetext"
assert k("notes/2026-07-22.md") == "path"
assert k("../sources/a.pdf") == "path"
PY
assert "dates are prose; dated file names stay paths" "0" "$?"

echo "--- nudge: by change since the last reflection, default 20 pages ---"
start() { printf '{}' | WIKI_ROOT="$RW" bash "$H/session-status.sh" 2>&1; }
assert "10 pages: no nudge" "0" "$(start | grep -c 'maintenance: reflect has never run over')"
for i in $(seq 10 22); do
  printf -- '---\ntype: concept\ntitle: N%s\n---\nn [index](index.md)\n' "$i" > "$RW/concepts/n$i.md"
  printf -- '- [N%s](n%s.md)\n' "$i" "$i" >> "$RW/concepts/index.md"
done
git -C "$RW" add -A; git -C "$RW" commit -qm more --no-verify
assert_contains "23 tracked pages and reflect never ran: nudge" "reflect has never run over these 23 pages" "$(start)"
printf -- '---\ntype: analysis\ntitle: R\n---\nr\n' > "$RW/analyses/reflection-$(date +%Y-%m-%d).md"
assert "a reflection today resets the count" "0" "$(start | grep -c 'pages changed since reflect')"
printf '{"reflect_nudge_pages": 0}\n' > "$RW/wiki.config.json"
rm "$RW/analyses/reflection-"*.md
assert "reflect_nudge_pages: 0 turns it off" "0" "$(start | grep -c 'reflect has never run over')"
rm -rf "$(dirname "$RW")"

echo "--- skill texts ---"
R=$(cat "$CORE/skills/reflect/SKILL.md"); WR=$(cat "$CORE/skills/wrap/SKILL.md")
assert_contains "reflect records pages that still hold, with evidence" "Checked, still holds" "$R"
assert_contains "no evidence, no holds" "No evidence, no \"holds\"" "$R"
assert_contains "a ticked box is not a human review" "never \`--by human:\`" "$R"
assert_contains "small passes run inline" "Small pass (inline)" "$R"
assert_contains "a harness without subagents reviews inline, capped" "If the harness has no subagents" "$R"
assert_contains "reflect can take one type at a time" "--type concept" "$R"
assert_contains "wrap re-checks up to 3 stale pages on the session's subject" "mini re-check" "$WR"
assert_contains "superseding writes OKF's pair" "superseded_by:\` and \`status: deprecated\`" "$WR"

finish
