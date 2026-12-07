#!/usr/bin/env bash
# Deterministic checkers on the shared fixture wiki, carried from commit 1 through c3: orphan and missed-link detection, query basics, the gate on broken links and crashing content, stale-source diff mode, the island check, reflect-scope, search health, malformed YAML, catalog, collision/index drift, rewrite-links.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- deterministic checkers (commit 1) ---"
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "broken links: none" "broken=0" "$core"
assert_contains "orphan detected"    "ORPHAN notes/orphan.md" "$core"
missed=$(python3 "$H/missed-links.py" "$W")
assert_contains "missed-link detected" "MISSED-LINK notes/orphan.md" "$missed"

echo "--- query ---"
qout=$($Q --root "$W" beta concept)
top=$(printf '%s\n' "$qout" | head -1 | awk '{print $2}')
assert "query top hit is beta.md" "concepts/beta.md" "$top"
qtype=$($Q --root "$W" --type entity alpha | head -1 | awk '{print $2}')
assert "type filter -> alpha.md" "entities/alpha.md" "$qtype"

echo "--- config seam (missed_link_stop) ---"
before=$(printf '%s\n' "$missed" | sed -n 's/^MISSED_LINKS=//p')
echo '{"missed_link_stop": ["Beta Concept"]}' > "$W/wiki.config.json"
after=$(python3 "$H/missed-links.py" "$W" | sed -n 's/^MISSED_LINKS=//p')
assert "stoplist drops the missed link" "$((before-1))" "$after"
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"
printf -- '---\ntype: entity\ntitle: Zedd\n---\nA product.\n' > "$W/entities/zedd.md"
printf -- '---\ntype: notes\ntitle: Zedd talk\n---\nWe discussed Zedd at length.\n' > "$W/notes/zedd-talk.md"
git -C "$W" add entities/zedd.md notes/zedd-talk.md 2>/dev/null
assert "a title under six characters is not checked" "$before" "$(python3 "$H/missed-links.py" "$W" | sed -n 's/^MISSED_LINKS=//p')"
echo '{"missed_link_short": ["Zedd"]}' > "$W/wiki.config.json"
assert "a listed short title is checked" "$((before+1))" "$(python3 "$H/missed-links.py" "$W" | sed -n 's/^MISSED_LINKS=//p')"
rm "$W/entities/zedd.md" "$W/notes/zedd-talk.md"
# put the fixture config (its lint_skip backlog) back; the two probes above overwrote it
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"; git -C "$W" add -A 2>/dev/null

echo "--- gate fails on a broken link ---"
cat > "$W/notes/orphan.md" <<'EOF'
---
type: notes
title: Orphan note
---
Now links a [missing page](../concepts/does-not-exist.md).
EOF
bash "$H/lint.sh" "$W" >/dev/null 2>&1; rc=$?
assert "lint.sh exits 1 on broken link" "1" "$rc"
git -C "$W" checkout -q -- notes/orphan.md   # restore

echo "--- stale-source diff mode (source changed across commits) ---"
echo "the source text CHANGED substantively" > "$W/sources/beta-src.md"
git -C "$W" add -A
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c2
stale=$(python3 "$H/stale-source.py" --range HEAD~1..HEAD "$W")
assert_contains "beta.md flagged RE-CHECK" "RE-CHECK concepts/beta.md" "$stale"

echo "--- gate does NOT fail OPEN on content that used to crash lint-core ---"
# whitespace-only link target [x](  ) once raised IndexError -> lint.sh printed OK/exit 0 while a
# real broken link on the same page slipped through. Must now exit nonzero, not 0.
printf -- '---\ntype: notes\ntitle: crashy\n---\nWhitespace [x](  ) and a real broken [y](nope.md).\n' > "$W/notes/crashy.md"
git -C "$W" add -A >/dev/null 2>&1
bash "$H/lint.sh" "$W" >/dev/null 2>&1; rc=$?
assert "crashy+broken content does not pass (nonzero exit)" "yes" "$([ "$rc" -ne 0 ] && echo yes || echo no)"
# a non-UTF-8 byte in a tracked page must not crash the gate open either
printf -- '---\ntype: notes\ntitle: bin\n---\nok \xff\xfe done\n' > "$W/notes/binbyte.md"
git -C "$W" add -A >/dev/null 2>&1
bash "$H/lint.sh" "$W" >/dev/null 2>&1; rc2=$?
assert "non-utf8 page does not crash the gate open" "yes" "$([ "$rc2" -ne 0 ] && echo yes || echo no)"
git -C "$W" rm -qf notes/crashy.md notes/binbyte.md >/dev/null 2>&1

echo "--- the island check does not crash on a backticked whitespace-only link target ---"
# The old graph-check.py did NOT strip inline code / fenced blocks like lint-core.py, so a page
# merely documenting the bad-link syntax inside backticks still hit `.split()[0]` on a
# whitespace-only target and raised IndexError, which made lint.sh's summary print "islands:?".
# Islands are now computed in lint-core.py from the same links as orphans; the guard stays.
printf -- '---\ntype: notes\ntitle: syntax doc\n---\nBad-link example: `[x](  )`. See [alpha](../entities/alpha.md).\n' > "$W/notes/syntaxdoc.md"
git -C "$W" add -A >/dev/null 2>&1
graph=$(python3 "$H/lint-core.py" "$W" 2>&1); rc=$?
assert "lint-core.py does not crash (exit 0)" "0" "$rc"
assert_contains "lint-core.py still reports the island count" " island=" "$graph"
lint_out=$(bash "$H/lint.sh" "$W" 2>&1)
assert "lint.sh summary no longer shows islands:?" "0" "$(printf '%s\n' "$lint_out" | grep -c 'islands:?')"
git -C "$W" rm -qf notes/syntaxdoc.md >/dev/null 2>&1

echo "--- reflect-scope caps + runs ---"
scope=$(python3 "$H/reflect-scope.py" "$W")
assert_contains "reflect-scope emits a count" "SCOPE_COUNT=" "$scope"

echo "--- reflect-scope includes a freshly committed contradiction-pair page ---"
# Seeded-contradiction self-test (pin #1 of 3): a page only becomes eligible for the
# reflect pass once it is actually committed to the fixture, mirroring how a real ingest
# lands. This does not judge the contradiction itself (that needs a subagent, see
# evals/reflect-contradiction.example.md); it only pins that reflect-scope.py's candidate
# list picks up the newly committed page via the oldest-timestamp lane.
cp "$ROOT/tests/fixtures/contradiction-a.md" "$W/entities/relay-node.md"
cp "$ROOT/tests/fixtures/contradiction-b.md" "$W/concepts/relay-node-defaults.md"
git -C "$W" add -A >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add relay-node contradiction pair" >/dev/null 2>&1
pair_scope=$(python3 "$H/reflect-scope.py" "$W")
assert_contains "reflect-scope includes the committed contradiction page" \
  "entities/relay-node.md" "$pair_scope"
git -C "$W" rm -qf entities/relay-node.md concepts/relay-node-defaults.md >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm "remove relay-node contradiction pair" >/dev/null 2>&1

echo "--- search health check (deterministic index-size tripwire) ---"
h=$($Q --root "$W" --health)
assert_contains "health emits a verdict" "verdict:" "$h"
assert_contains "health scopes itself to the size tripwire" "recall tripwire" "$h"

echo "--- malformed-YAML frontmatter is caught + fails the gate ---"
# a `related:` markdown link opens a flow sequence YAML can't parse (breaks Obsidian + any parser)
printf -- '---\ntype: notes\ntitle: bad fm\nrelated: [Widget](../entities/widget.md)\n---\nbody\n' > "$W/notes/badfm.md"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "malformed frontmatter flagged" "BADYAML notes/badfm.md" "$core"
bash "$H/lint.sh" "$W" >/dev/null 2>&1; rc=$?
assert "gate fails on malformed frontmatter" "1" "$rc"
# a VALID flow sequence must NOT be flagged
printf -- '---\ntype: notes\ntitle: good fm\ntags: [a, b, c]\n---\nbody\n' > "$W/notes/goodfm.md"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert "valid flow sequence not flagged" "0" "$(printf '%s\n' "$core" | grep -c 'BADYAML notes/goodfm.md')"
git -C "$W" rm -qf notes/badfm.md notes/goodfm.md >/dev/null 2>&1

echo "--- catalog + neighbors ---"
cout=$($Q --root "$W" --catalog)
assert_contains "catalog reports page count" "catalog.tsv" "$cout"
assert_contains "catalog lists beta.md" "concepts/beta.md" "$(cat "$W/catalog.tsv")"
nout=$($Q --root "$W" --neighbors beta concept)
assert_contains "neighbors surfaces a 1-hop link" "entities/alpha.md" "$nout"

echo "--- collision + index-drift advisories ---"
cat > "$W/concepts/beta-dup.md" <<'EOF'
---
type: concept
title: Beta Concept
---
A second page claiming the name "Beta Concept".
EOF
cat > "$W/concepts/gamma.md" <<'EOF'
---
type: concept
title: Gamma Concept
---
A page the concepts index does not list.
EOF
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "duplicate title flagged" 'COLLISION "Beta Concept"' "$core"
assert_contains "collision names the duplicate page" "concepts/beta-dup.md" "$core"
assert_contains "unindexed page flagged" "UNINDEXED concepts/gamma.md" "$core"
assert "indexed page not flagged" "0" "$(printf '%s\n' "$core" | grep -c 'UNINDEXED concepts/beta.md')"
bash "$H/lint.sh" "$W" >/dev/null 2>&1; rc=$?
assert "unindexed page refuses the gate (every error rule refuses)" "1" "$rc"
python3 - "$W" <<'PY'
import json, sys
p = sys.argv[1] + "/wiki.config.json"
c = json.load(open(p)); c["collision_exempt"] = ["beta concept"]
json.dump(c, open(p, "w"))
PY
git -C "$W" add wiki.config.json >/dev/null 2>&1   # the gate reads the staged config
core=$(python3 "$H/lint-core.py" "$W")
assert "collision_exempt drops the collision" "0" "$(printf '%s\n' "$core" | grep -c 'COLLISION')"
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"; git -C "$W" add wiki.config.json >/dev/null 2>&1
git -C "$W" rm -qf concepts/beta-dup.md concepts/gamma.md >/dev/null 2>&1

echo "--- rewrite-links: dry-run plans, apply repoints, lint stays green ---"
git -C "$W" mv concepts/beta.md concepts/beta-renamed.md
dry=$(python3 "$H/rewrite-links.py" concepts/beta.md concepts/beta-renamed.md "$W")
assert_contains "dry-run plans the alpha rewrite" "REWRITE entities/alpha.md" "$dry"
assert_contains "dry-run leaves files untouched" "(../concepts/beta.md)" "$(cat "$W/entities/alpha.md")"
python3 "$H/rewrite-links.py" concepts/beta.md concepts/beta-renamed.md "$W" --apply >/dev/null
assert_contains "apply repoints alpha's link" "(../concepts/beta-renamed.md)" "$(cat "$W/entities/alpha.md")"
assert_contains "apply repoints the index link" "(beta-renamed.md)" "$(cat "$W/concepts/index.md")"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "no broken links after rename+rewrite" "broken=0" "$core"
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c3

finish
