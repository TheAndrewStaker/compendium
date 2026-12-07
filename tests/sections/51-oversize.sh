#!/usr/bin/env bash
# OVERSIZE (plan V5): a content page whose prose outgrew one subject. On the home wiki it names
# initiatives/mcp-midi-control.md (17k words of status log) and not reference/movie-collection.md
# (21k words, 90% table rows: a catalogue, scaled by content). An error rule (`oversize`; a page can be named in lint_skip),
# threshold `page_max_words` (default 8000; 0 turns it off).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

ZW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$ZW" --owner Tester >/dev/null
git -C "$ZW" init -q; git -C "$ZW" config user.name t; git -C "$ZW" config user.email t@t
python3 - "$ZW" <<'PY'
import sys, os
w = sys.argv[1]
fm = "---\ntype: {t}\ntitle: {n}\ndescription: A test page.\n---\n"
def put(rel, t, body):
    os.makedirs(os.path.join(w, os.path.dirname(rel)), exist_ok=True)
    open(os.path.join(w, rel), "w", encoding="utf-8").write(fm.format(t=t, n=rel) + body)
prose = "\n".join("Session %d: the device answered the probe and the fix held. " % i * 3 for i in range(120))
put("concepts/big.md", "concept", prose + "\n")                                  # ~3,600 words
put("concepts/small.md", "concept", "A short page.\n")
put("reference/catalogue.md", "reference", "| Title | Year | Format |\n|---|---|---|\n"
    + "\n".join("| Film number %d with a long descriptive title | 19%02d | Blu-ray |" % (i, i % 100) for i in range(400))
    + "\nA catalogue.\n")                                                            # tables: data
put("concepts/coded.md", "concept", "```\n" + ("token " * 5000) + "\n```\nShort prose.\n")
PY
# the fixture is deliberately untidy (orphans, no review dates): record that backlog, not oversize
git -C "$ZW" add -A; python3 "$H/lint.py" --baseline "$ZW" >/dev/null; git -C "$ZW" add -A; git -C "$ZW" commit -qm seed --no-verify
setmax() { python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['page_max_words']=int(sys.argv[2]); json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json" "$1"; }
core() { python3 "$H/lint-core.py" "$ZW" 2>&1; }

echo "--- default 8000: nothing here is that large ---"
assert "under the default, no OVERSIZE" "0" "$(core | grep -c 'OVERSIZE')"
setmax 2000
echo "--- threshold 2000 ---"
assert_contains "long prose is named, with the remedy" "OVERSIZE concepts/big.md" "$(core)"
assert_contains "and the remedy" "merge-split" "$(core | grep 'OVERSIZE concepts/big.md')"
assert "a mostly-table page is data, never flagged" "0" "$(core | grep -c 'OVERSIZE reference/catalogue.md')"
assert "code blocks do not count as prose" "0" "$(core | grep -c 'OVERSIZE concepts/coded.md')"
assert "a short page is not flagged" "0" "$(core | grep -c 'OVERSIZE concepts/small.md')"
assert "counted" "1" "$(core | sed -n 's/.*oversize=\([0-9]*\).*/\1/p')"
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert_contains "lint's summary carries it" "oversize:1" "$out"
assert "an error rule: lint refuses" "1" "$rc"
assert_contains "with its ERROR line" "  ERROR oversize=1" "$out"
setmax 0
assert "page_max_words 0 turns it off" "0" "$(core | grep -c 'OVERSIZE')"
setmax 2000
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['lint_skip']=dict(c.get('lint_skip') or {}, oversize=['concepts/big.md']); json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json"
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a lint_skip entry passes the oversize page" "0" "$rc"
assert "and hides its finding" "0" "$(printf '%s\n' "$out" | grep -c 'OVERSIZE')"
rm -rf "$(dirname "$ZW")"

finish
