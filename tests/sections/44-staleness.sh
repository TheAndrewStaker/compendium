#!/usr/bin/env bash
# Staleness is one rule (wikilib.stale_reason, used by lint and reflect), in this order:
# superseded/deprecated -> never; OKF stale_after present -> it alone decides (an unparseable one
# is never fresh); no stale_after -> never stale (OKF 5.5, 11.2). An evergreen page without one is
# NO-REVIEW-DATE instead; dated-record types and stale_exempt_dirs owe none.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- staleness precedence ---"
SW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$SW" >/dev/null
git -C "$SW" init -q
page() { # page <path> <frontmatter lines...>
  local p="$1"; shift
  { printf -- '---\n'; printf '%s\n' "$@"; printf -- '---\nbody\n'; } > "$SW/$p"
}
old='generated: {by: "process:compendium", at: 2020-01-01}'
page concepts/old-concept.md 'type: concept' 'title: Old Concept' "$old"
page concepts/rewritten.md 'type: concept' 'title: Rewritten' \
  "generated: {by: \"process:compendium\", at: $(date +%Y-%m-%d)}" 'verified: {by: "process:compendium", at: 2020-01-01T00:00:00Z}'
page decisions/old-decision.md 'type: decision-log' 'title: Old Decision' "$old"
page analyses/old-analysis.md 'type: analysis' 'title: Old Analysis' "$old"
page notes/old-note.md 'type: notes' 'title: Old Note' "$old"
page concepts/superseded.md 'type: concept' 'title: Superseded' "$old" 'superseded_by: concepts/old-concept.md'
page concepts/deprecated.md 'type: concept' 'title: Deprecated' "$old" 'status: deprecated'
page concepts/future.md 'type: concept' 'title: Future' "$old" 'stale_after: 2999-01-01'
page analyses/passed.md 'type: analysis' 'title: Passed' "$old" 'stale_after: 2021-01-01'
page concepts/garbage.md 'type: concept' 'title: Garbage' "$old" 'stale_after: next spring'
git -C "$SW" add -A
core=$(python3 "$H/lint-core.py" "$SW" 2>&1)
assert "an old concept with no stale_after is not stale (no calendar)" "0" "$(printf '%s\n' "$core" | grep -c 'STALE concepts/old-concept.md')"
assert_contains "it owes a review date instead" "NO-REVIEW-DATE concepts/old-concept.md" "$core"
assert "a page with a stale_after owes none" "0" "$(printf '%s\n' "$core" | grep -c 'NO-REVIEW-DATE concepts/future.md')"
for p in decisions/old-decision.md analyses/old-analysis.md notes/old-note.md; do
  assert "a dated record is never stale and owes no review date: $p" "0" "$(printf '%s\n' "$core" | grep -cE "(STALE|NO-REVIEW-DATE) $p")"
done
assert "a superseded page is never stale" "0" "$(printf '%s\n' "$core" | grep -c 'STALE concepts/superseded.md')"
assert "a deprecated page is never stale" "0" "$(printf '%s\n' "$core" | grep -c 'STALE concepts/deprecated.md')"
assert "a future stale_after keeps an old concept fresh (it alone decides)" "0" \
  "$(printf '%s\n' "$core" | grep -c 'STALE concepts/future.md')"
assert_contains "a passed stale_after makes even a dated record stale" "STALE analyses/passed.md (stale_after 2021-01-01 passed)" "$core"
assert_contains "an unparseable stale_after is never fresh" "STALE concepts/garbage.md (stale_after 'next spring' does not parse" "$core"
trust=$(cd "$SW" && WIKI_ROOT="$SW" python3 "$CORE/bin/wiki-query" --trust concepts/garbage.md 2>&1)
assert_contains "and --trust reads it as STALE too" "STALE" "$trust"

echo "--- configuration ---"
python3 - "$SW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["stale_exempt_types"] = []
json.dump(c, open(p, "w"))
PY
core=$(python3 "$H/lint-core.py" "$SW" 2>&1)
assert_contains "stale_exempt_types: [] makes every type owe a review date" "NO-REVIEW-DATE decisions/old-decision.md" "$core"
python3 - "$H" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import wikilib
assert wikilib.DEFAULTS["stale_exempt_types"] == ["decision-log", "decision", "analysis", "notes", "note", "archive"]
PY
assert "the default exempt types are the dated-record types" "0" "$?"
echo "--- verified keeps each actor's newest event (OKF 5.2) ---"
FM="python3 $CORE/bin/wiki-fm"
page concepts/v.md 'type: concept' 'title: V' "$old"
$FM set "$SW/concepts/v.md" verified=2024-01-01 --by human:andrew >/dev/null
$FM set "$SW/concepts/v.md" verified=2024-02-01 >/dev/null
v=$($FM get "$SW/concepts/v.md" verified)
assert_contains "a process re-check keeps the person's review" 'human:andrew' "$v"
assert_contains "beside the process event" 'process:compendium' "$v"
trust=$(cd "$SW" && WIKI_ROOT="$SW" python3 "$CORE/bin/wiki-query" --trust concepts/v.md 2>&1)
assert_contains "so the page stays human-reviewed" "human-reviewed" "$trust"
$FM set "$SW/concepts/v.md" verified=2024-03-01 >/dev/null
assert "a second process stamp replaces only its own event" "1" "$($FM get "$SW/concepts/v.md" verified | grep -o 'process:compendium' | wc -l | tr -d ' ')"
out=$($FM set "$SW/concepts/v.md" verified=now --by andrew 2>&1); rc=$?
assert "--by needs an OKF actor" "1" "$rc"
page concepts/block.md 'type: concept' 'title: Block' "$old" 'verified:' '  - by: "human:andrew"' '    at: 2024-01-01'
out=$($FM set "$SW/concepts/block.md" verified=now 2>&1); rc=$?
assert "OKF's block-list verified is accepted" "0" "$rc"
v=$($FM get "$SW/concepts/block.md" verified)
assert_contains "and keeps its event" 'human:andrew' "$v"
assert "and leaves no dangling list item" "0" "$(grep -c '^  - by' "$SW/concepts/block.md")"
page concepts/sa.md 'type: concept' 'title: SA' "$old" 'stale_after: 2021-01-01'
out=$($FM set "$SW/concepts/sa.md" verified=now 2>&1)
assert "a recorded re-check moves a passed stale_after forward" "0" "$(python3 "$H/lint-core.py" "$SW" 2>&1 | grep -c 'STALE concepts/sa.md')"
rm -rf "$(dirname "$SW")"

echo "--- OKF tree conformance: index frontmatter, superseded pages (lint --fix) ---"
TW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$TW" >/dev/null
git -C "$TW" init -q
v=$(python3 "$CORE/bin/wiki-okf" validate "$TW" 2>&1); rc=$?
assert "a scaffolded wiki validates as an OKF bundle with 0 errors" "0" "$rc"
cp "$TW/concepts/index.md" "$TW/idx.body"
{ printf -- '---\ntype: index\ntitle: Concepts\n---\n\n'; cat "$TW/idx.body"; } > "$TW/concepts/index.md"; rm "$TW/idx.body"
printf -- '---\ntype: concept\ntitle: Old\nsuperseded_by: concepts/new.md\n---\nold\n' > "$TW/concepts/old.md"
printf -- '---\ntype: concept\ntitle: Odd\nsuperseded_by: concepts/new.md\nstatus: retired\n---\nodd\n' > "$TW/concepts/odd.md"
git -C "$TW" add -A
port=$(cd "$TW" && python3 "$H/frontmatter-portability.py" "$TW" 2>&1)
assert_contains "frontmatter on a subdirectory index.md is reported" "PORT-INDEXFM concepts/index.md" "$port"
assert "the bundle-root index is not" "0" "$(printf '%s\n' "$port" | grep -c 'PORT-INDEXFM index.md')"
v=$(python3 "$CORE/bin/wiki-okf" validate "$TW" 2>&1); rc=$?
assert "and the reference rule refuses it" "1" "$rc"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']=dict(c.get('advisory_budgets') or {}, index_fm=0); json.dump(c, open(p,'w'), indent=2)" "$TW/wiki.config.json"
out=$(bash "$H/lint.sh" "$TW" 2>&1); rc=$?
assert_contains "an index_fm budget of 0 names the index" "BUDGET index_fm=1 limit=0" "$out"
assert "and refuses" "1" "$rc"
fix=$(python3 "$H/lint-fix.py" "$TW" 2>&1)
assert_contains "lint --fix strips it" "FIXED index-fm concepts/index.md" "$fix"
assert "keeping the body" "1" "$(grep -c 'Index of `concepts/`' "$TW/concepts/index.md")"
assert "and no frontmatter is left" "0" "$(head -1 "$TW/concepts/index.md" | grep -c '^---')"
assert_contains "a superseded page gets status: deprecated (OKF 5.4)" "FIXED deprecate concepts/old.md" "$fix"
assert "written once" "1" "$(grep -c '^status: deprecated' "$TW/concepts/old.md")"
assert "a status a person set is left alone" "0" "$(printf '%s\n' "$fix" | grep -c 'deprecate concepts/odd.md')"
v=$(python3 "$CORE/bin/wiki-okf" validate "$TW" 2>&1); rc=$?
assert "after the fix the tree validates again" "0" "$rc"
fix=$(python3 "$H/lint-fix.py" "$TW" 2>&1)
assert "a second --fix changes nothing" "0" "$(printf '%s\n' "$fix" | grep -c 'FIXED index-fm\|FIXED deprecate')"
rm -rf "$(dirname "$TW")"

finish
