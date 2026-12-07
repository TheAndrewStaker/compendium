#!/usr/bin/env bash
# ORPHAN and ISLAND from one link graph. ORPHAN: a page with no incoming link. ISLAND: a page
# that has incoming links but no path to it from the entry map (entry_pages, default
# KNOWLEDGE.md), following links forward. One page is never both.
# Sourced setup (tests/lib.sh) gives CORE, H, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

IW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$IW" >/dev/null 2>&1
git -C "$IW" init -q; git -C "$IW" config user.name t; git -C "$IW" config user.email t@t
pg() { # pg <rel> <body>: a typed page
  mkdir -p "$(dirname "$IW/$1")"
  printf -- '---\ntype: concept\ntitle: %s\n---\n%s\n' "$(basename "$1" .md)" "$2" > "$IW/$1"; }
pg concepts/alpha.md "Alpha, the reachable page."
printf -- '- [Alpha](alpha.md)\n' >> "$IW/concepts/index.md"
# A and B link each other, A links out to a reachable page; nothing reachable links A or B.
pg notes/a.md "A cites [b](b.md) and [alpha](../concepts/alpha.md)."
pg notes/b.md "B cites [a](a.md)."
# Reachable only through an index, an archive page, or a superseded page.
pg notes/viaindex.md "Listed in the notes index."
printf -- '- [Via index](viaindex.md)\n' >> "$IW/notes/index.md"
pg archive/old.md "Old work, see [via archive](../notes/viaarchive.md)."
printf -- '- [Old](old.md)\n' >> "$IW/archive/index.md"
pg notes/viaarchive.md "Reached only through the archive."
printf -- '---\ntype: concept\ntitle: oldc\nstatus: deprecated\nsuperseded_by: alpha.md\n---\nSuperseded by [alpha](alpha.md); see [via superseded](../notes/viasup.md).\n' \
  > "$IW/concepts/oldc.md"
printf -- '- [Oldc](oldc.md)\n' >> "$IW/concepts/index.md"
pg notes/viasup.md "Reached only through a superseded page."
git -C "$IW" add -A; git -C "$IW" commit -qm seed --no-verify

# The whole lint (not lint-core alone), so a finding from any checker is seen.
core() { python3 "$H/lint.py" "$IW" 2>&1; }

echo "--- a pair that only links each other (and out) is ISLAND, not ORPHAN ---"
out=$(core)
assert_contains "A is an island" "  ISLAND notes/a.md (has incoming links, but no path from KNOWLEDGE.md)" "$out"
assert_contains "B is an island" "  ISLAND notes/b.md (has incoming links, but no path from KNOWLEDGE.md)" "$out"
assert "neither is an orphan" "0" "$(printf '%s\n' "$out" | grep -c 'ORPHAN notes/[ab]\.md')"
assert_contains "the core count line carries island=2" " island=2" "$(python3 "$H/lint-core.py" "$IW" 2>&1)"
assert_contains "the summary counts two islands" "islands:2" "$out"

echo "--- a page with no incoming link is ORPHAN only ---"
pg notes/lonely.md "Nobody links here."
git -C "$IW" add -A
out=$(core)
assert_contains "the new page is an orphan" "  ORPHAN notes/lonely.md" "$out"
assert "and not also an island" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/lonely.md')"
git -C "$IW" rm -qf notes/lonely.md

echo "--- traversal passes through indexes, archive and superseded pages ---"
out=$(core)
assert "a page reached through an index is no island" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/viaindex.md')"
assert "a page reached through an archive page is no island" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/viaarchive.md')"
assert "a page reached through a superseded page is no island" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/viasup.md')"
assert "an exempt page (an index) is never an island" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND .*index.md')"

echo "--- lint_skip passes over one island page only ---"
cp "$IW/wiki.config.json" "$IW/cfg.bak"
python3 - "$IW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["lint_skip"] = {"islands": ["notes/a.md"]}
json.dump(c, open(p, "w"), indent=2)
PY
out=$(python3 "$H/lint.py" "$IW" 2>&1); rc=$?
assert "the other island still refuses" "1" "$rc"
assert "the skipped page is not shown" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/a.md')"
assert_contains "the other island is shown" "  ISLAND notes/b.md" "$out"
assert_contains "and counted alone" "  ERROR islands=1" "$out"
assert "the skip entry is used" "0" "$(printf '%s\n' "$out" | grep -c 'SKIP-UNUSED islands')"

echo "--- a path with a space in an ISLAND line matches lint_skip ---"
pg "notes/Release Plan.md" "Plan cites [c](c.md)."
pg notes/c.md "C cites [the plan](<Release Plan.md>) and [alpha](../concepts/alpha.md)."
git -C "$IW" add -A
out=$(core)
assert_contains "the spaced page is reported whole" "  ISLAND notes/Release Plan.md (has incoming links" "$out"
python3 - "$IW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c["lint_skip"] = {"islands": ["notes/a.md", "notes/b.md", "notes/c.md", "notes/Release Plan.md"]}
json.dump(c, open(p, "w"), indent=2)
PY
out=$(python3 "$H/lint.py" "$IW" 2>&1)
assert "the spaced page is skipped" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/Release Plan.md')"
assert "its skip entry is used" "0" "$(printf '%s\n' "$out" | grep -c 'SKIP-UNUSED')"
assert "no island refuses" "0" "$(printf '%s\n' "$out" | grep -c 'ERROR islands')"
git -C "$IW" rm -qf "notes/Release Plan.md" notes/c.md
mv "$IW/cfg.bak" "$IW/wiki.config.json"

echo "--- entry_pages naming a missing page is a CONFIG refusal ---"
cp "$IW/wiki.config.json" "$IW/cfg.bak"
python3 - "$IW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["entry_pages"] = ["MAP.md"]
json.dump(c, open(p, "w"), indent=2)
PY
out=$(python3 "$H/lint.py" "$IW" 2>&1); rc=$?
assert_contains "the CONFIG line names it" "  CONFIG entry_pages names MAP.md, which is not a tracked page" "$out"
assert "and lint refuses" "1" "$rc"
assert_contains "the verdict says why" "entry_pages" "$(printf '%s\n' "$out" | grep '^FAIL')"
mv "$IW/cfg.bak" "$IW/wiki.config.json"

echo "--- no KNOWLEDGE.md and no entry_pages: undirected fallback, one line per page ---"
git -C "$IW" rm -qf KNOWLEDGE.md
pg notes/d.md "D cites [e](e.md)."
pg notes/e.md "E cites [d](d.md)."
git -C "$IW" add -A
out=$(core)
assert "a and b join the main cluster through alpha, so are not flagged" "0" \
  "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/[ab]\.md')"
assert "an indexed page in the main cluster is not flagged" "0" "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/viaindex.md')"
# KNOWLEDGE.md was the archive cluster's only tie to the rest, so that cluster is cut off too:
# its one linked non-exempt page (the archive index itself is exempt) and the d-e pair.
assert "only the cut-off pages are flagged, one line per page" "3" "$(printf '%s\n' "$out" | grep -c '  ISLAND ')"
assert_contains "the archive-only page is one" "  ISLAND notes/viaarchive.md (has incoming links, but outside the largest linked cluster" "$out"
assert_contains "d is one of them" "  ISLAND notes/d.md" "$out"
assert_contains "e is the other" "  ISLAND notes/e.md" "$out"
assert "no CONFIG refusal without an explicit entry_pages" "0" "$(printf '%s\n' "$out" | grep -c 'CONFIG entry_pages')"

echo "--- a link to a folder reaches that folder's index.md ---"
FW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$FW" >/dev/null 2>&1
git -C "$FW" init -q; git -C "$FW" config user.name t; git -C "$FW" config user.email t@t
mkdir -p "$FW/notes"
printf -- '---\ntype: concept\ntitle: listed\n---\nListed only in the notes index.\n' > "$FW/notes/listed.md"
printf -- '- [Listed](listed.md)\n' >> "$FW/notes/index.md"
# The entry map names the folder, the way a layer table does: [notes/](notes/).
printf -- '\nFolders: [notes/](notes/) and [the root](./).\n' >> "$FW/KNOWLEDGE.md"
# Drop any file link from the entry map to the notes index, so only the folder link reaches it.
python3 - "$FW/KNOWLEDGE.md" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
open(p, "w").write(re.sub(r"\]\(notes/index\.md\)", "](notes/)", s))
PY
git -C "$FW" add -A; git -C "$FW" commit -qm seed --no-verify
out=$(python3 "$H/lint.py" "$FW" 2>&1)
assert "a page listed in a folder's index, the folder linked from the map, is no island" "0" \
  "$(printf '%s\n' "$out" | grep -c 'ISLAND notes/listed.md')"
assert "a link to the root folder does not break the walk" "0" "$(printf '%s\n' "$out" | grep -c 'Traceback')"
rm -rf "$(dirname "$FW")"

rm -rf "$(dirname "$IW")"
finish
