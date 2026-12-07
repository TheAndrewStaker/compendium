#!/usr/bin/env bash
# neighbor-scope grading, wiki-links, link-mentions, one corpus definition for graph and search.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- neighbor-scope: cosmetic edits stay silent, and each nudge says why ---"
NS="$(mktemp -d)/wiki"
mkdir -p "$NS"/{entities,analyses,sources}
printf -- '---\ntype: entity\ntitle: Widget Platform\ndescription: d\n---\nIt processes 4.19B rates.\n' \
  > "$NS/entities/widget-platform.md"
printf -- '---\ntype: analysis\ntitle: Restater\ntimestamp: 2026-01-01\nsynthesized_from: ../sources/s.md\n---\nThe [platform](../entities/widget-platform.md) reports 4.19B rates.\n' \
  > "$NS/analyses/restater.md"
printf -- '---\ntype: analysis\ntitle: Synth\ntimestamp: 2026-01-01\nsynthesized_from: ../entities/widget-platform.md\n---\nBuilt from the [platform](../entities/widget-platform.md).\n' \
  > "$NS/analyses/synth.md"
printf -- '---\ntype: analysis\ntitle: Pointer\ntimestamp: 2026-01-01\nsynthesized_from: ../sources/s.md\n---\nSee the [platform](../entities/widget-platform.md).\n' \
  > "$NS/analyses/pointer.md"
printf 'src\n' > "$NS/sources/s.md"
git -C "$NS" init -q
git -C "$NS" add -A
git -C "$NS" -c user.name=t -c user.email=t@t commit -qm c1

# frontmatter-only change is not a claim change
python3 - "$NS" <<'PYEOF'
import sys
p = sys.argv[1] + "/entities/widget-platform.md"
s = open(p).read().replace("type: entity", "type: entity\ntags: [x]", 1)
open(p, "w").write(s)
PYEOF
git -C "$NS" add -A
assert "a frontmatter-only edit does not nudge" "NEIGHBORS=0" \
  "$(python3 "$H/neighbor-scope.py" "$NS" | tail -1)"
git -C "$NS" checkout -- . ; git -C "$NS" reset -q

# whitespace-only change is not a claim change
printf '\n\n' >> "$NS/entities/widget-platform.md"
git -C "$NS" add -A
assert "a whitespace-only edit does not nudge" "NEIGHBORS=0" \
  "$(python3 "$H/neighbor-scope.py" "$NS" | tail -1)"
git -C "$NS" checkout -- . ; git -C "$NS" reset -q

# a changed figure is a claim change, and the reasons are graded
python3 - "$NS" <<'PYEOF'
import sys
p = sys.argv[1] + "/entities/widget-platform.md"
open(p, "w").write(open(p).read().replace("4.19B", "9.99B"))
PYEOF
git -C "$NS" add -A
out=$(python3 "$H/neighbor-scope.py" "$NS")
assert "a changed figure nudges all three linkers" "NEIGHBORS=3" "$(printf '%s\n' "$out" | tail -1)"
assert_contains "the page repeating the figure is RESTATES" "analyses/restater.md links entities/widget-platform.md (RESTATES 4.19B)" "$out"
assert_contains "the page built from it is SYNTHESIS" "analyses/synth.md links entities/widget-platform.md (SYNTHESIS" "$out"
assert_contains "the see-also page is only MENTIONS" "analyses/pointer.md links entities/widget-platform.md (MENTIONS)" "$out"
assert "RESTATES is ranked first so the cap keeps it" "analyses/restater.md" \
  "$(printf '%s\n' "$out" | head -1 | awk '{print $2}')"
# a bare year is on nearly every page; admitting it would mark the whole wiki as restating
printf -- '---\ntype: analysis\ntitle: Yearly\ntimestamp: 2026-01-01\nsynthesized_from: ../sources/s.md\n---\nIn 2026 the [platform](../entities/widget-platform.md) shipped.\n' \
  > "$NS/analyses/yearly.md"
python3 - "$NS" <<'PYEOF'
import sys
p = sys.argv[1] + "/entities/widget-platform.md"
open(p, "w").write(open(p).read().replace("It processes", "In 2026 it processes"))
PYEOF
git -C "$NS" add -A
yr=$(python3 "$H/neighbor-scope.py" "$NS")
assert "a bare year is not treated as a restated value" "0" \
  "$(printf '%s\n' "$yr" | grep -c 'RESTATES 2026')"
rm -rf "$(dirname "$NS")"

echo "--- wiki-links: the backlink direction markdown does not give you ---"
WL="$(mktemp -d)/wiki"
mkdir -p "$WL"/{entities,concepts,analyses}
printf -- '---\ntype: entity\ntitle: Widget Platform\ndescription: d\n---\nSee [Gadget](../concepts/gadget.md).\n' > "$WL/entities/widget-platform.md"
printf -- '---\ntype: concept\ntitle: Gadget\n---\nA gadget.\n' > "$WL/concepts/gadget.md"
printf -- '---\ntype: analysis\ntitle: Report\n---\nOn [Widget Platform](../entities/widget-platform.md).\n' > "$WL/analyses/report.md"
printf -- '---\ntype: analysis\ntitle: Second\n---\nCiting [Report](report.md).\n' > "$WL/analyses/second.md"
git -C "$WL" init -q
git -C "$WL" add -A
git -C "$WL" -c user.name=t -c user.email=t@t commit -qm c1
Q2="python3 $CORE/bin/wiki-links"
one=$($Q2 --root "$WL" widget-platform)
assert_contains "an inbound link is reported" "<- analyses/report.md" "$one"
assert_contains "an outbound link is reported" "-> concepts/gadget.md" "$one"
assert "depth 1 finds exactly the two neighbours" "LINKS=2" "$(printf '%s\n' "$one" | tail -1)"
two=$($Q2 --root "$WL" widget-platform --depth 2)
assert_contains "depth 2 reaches the second-hop citer" "analyses/second.md" "$two"
assert "an --in scan drops the outbound side" "LINKS=1" \
  "$($Q2 --root "$WL" widget-platform --in | tail -1)"
assert "a --type filter narrows the result" "LINKS=1" \
  "$($Q2 --root "$WL" widget-platform --type concept | tail -1)"
assert "a bare name resolves to the page" "LINKS=2" \
  "$($Q2 --root "$WL" entities/widget-platform.md | tail -1)"
assert "an unknown page is an error, not an empty answer" "2" \
  "$($Q2 --root "$WL" nope >/dev/null 2>&1; echo $?)"
assert_contains "--json carries the direction" '"direction": "in"' "$($Q2 --root "$WL" widget-platform --json)"
rm -rf "$(dirname "$WL")"

echo "--- link-mentions: fixes what missed-links reports, and leaves quotes alone ---"
LM="$(mktemp -d)/wiki"
mkdir -p "$LM"/{entities,analyses,sources}
printf -- '---\ntype: entity\ntitle: Widget Platform\ndescription: a platform\n---\nThe platform.\n' \
  > "$LM/entities/widget-platform.md"
cat > "$LM/analyses/mentions.md" <<'EOF'
---
type: analysis
title: Mentions
timestamp: 2026-01-01
synthesized_from: ../sources/s.md
---

## Widget Platform in a heading must not be linked

> A quote naming Widget Platform verbatim must survive untouched.

Prose naming Widget Platform once, then Widget Platform again.

`Widget Platform` in code is not a mention, and neither is:

```
Widget Platform in a fence
```

An [existing link](../entities/widget-platform.md) is a different case.
EOF
printf 'src\n' > "$LM/sources/s.md"
git -C "$LM" init -q
git -C "$LM" add -A
git -C "$LM" -c user.name=t -c user.email=t@t commit -qm c1

# the existing link means this page is NOT a missed mention at all
assert "a page that already links the target reports nothing" "MISSED_LINKS=0" \
  "$(python3 "$H/missed-links.py" "$LM" | tail -1)"

# drop the existing link so the page becomes a genuine miss
sed -i.bak 's|An \[existing link\](../entities/widget-platform.md) is a different case.|A trailing sentence.|' "$LM/analyses/mentions.md"
rm -f "$LM/analyses/mentions.md.bak"
assert "now it is reported once" "MISSED_LINKS=1" "$(python3 "$H/missed-links.py" "$LM" | tail -1)"

dry=$(python3 "$H/link-mentions.py" "$LM")
assert_contains "dry-run plans the insertion" "LINK analyses/mentions.md" "$dry"
assert "dry-run writes nothing" "MISSED_LINKS=1" "$(python3 "$H/missed-links.py" "$LM" | tail -1)"

python3 "$H/link-mentions.py" "$LM" --apply >/dev/null
assert "apply clears the advisory" "MISSED_LINKS=0" "$(python3 "$H/missed-links.py" "$LM" | tail -1)"
body=$(cat "$LM/analyses/mentions.md")
assert "the blockquote is untouched" "1" \
  "$(printf '%s\n' "$body" | grep -c '^> A quote naming Widget Platform verbatim must survive untouched.$')"
assert "the heading is untouched" "1" \
  "$(printf '%s\n' "$body" | grep -c '^## Widget Platform in a heading must not be linked$')"
assert "the inline code span is untouched" "1" \
  "$(printf '%s\n' "$body" | grep -c '^`Widget Platform` in code')"
assert "the fenced line is untouched" "1" \
  "$(printf '%s\n' "$body" | grep -c '^Widget Platform in a fence$')"
assert "exactly one link was inserted" "1" \
  "$(printf '%s\n' "$body" | grep -c 'Widget Platform\](../entities/widget-platform.md)')"
assert "the second prose mention stays plain" "1" \
  "$(printf '%s\n' "$body" | grep -c 'then Widget Platform again')"
assert "apply is idempotent" "LINKED=0" "$(python3 "$H/link-mentions.py" "$LM" --apply | tail -1 | grep -o 'LINKED=0')"
rm -rf "$(dirname "$LM")"

echo "--- one corpus definition for the graph and for search ---"
CORP="$(mktemp -d)"
git -C "$CORP" init -q
git -C "$CORP" config user.name test
git -C "$CORP" config user.email test@example.invalid
mkdir -p "$CORP/concepts" "$CORP/skills/tooling" "$CORP/projects/repo/memory"
printf -- '---\ntype: concept\ntitle: Widget Calibration\n---\nwidget calibration procedure\n' \
  > "$CORP/concepts/widget.md"
printf -- '# SKILL\nwidget calibration widget calibration widget calibration\n' \
  > "$CORP/skills/tooling/SKILL.md"
printf -- '# memory\nwidget calibration widget calibration widget calibration\n' \
  > "$CORP/projects/repo/memory/widget.md"
git -C "$CORP" add -A >/dev/null 2>&1
git -C "$CORP" commit -qm seed
top=$($Q --root "$CORP" --limit 1 widget calibration | awk '{print $2}')
assert "search ranks the wiki page over tooling and memory" "concepts/widget.md" "$top"
noise=$($Q --root "$CORP" --limit 10 widget calibration | grep -c 'skills/\|/memory/')
assert "tooling and memory are absent from search results" "0" "$noise"
# A tooling page that a tooling page links, with no path from the entry map: if tooling entered
# the graph it would be an ISLAND (a linkless fixture could not show that, since an unlinked page
# is an orphan, never an island).
printf -- '# guide\nsee [the skill](SKILL.md)\n' > "$CORP/skills/tooling/guide.md"
printf -- '# SKILL\nwidget calibration, see [guide](guide.md)\n' > "$CORP/skills/tooling/SKILL.md"
printf -- '# Map\n[Widget](concepts/widget.md)\n' > "$CORP/KNOWLEDGE.md"
git -C "$CORP" add -A >/dev/null 2>&1
cgraph=$(python3 "$H/lint-core.py" "$CORP" 2>&1)
assert "tooling is not an island in the wiki graph" "0" \
  "$(printf '%s\n' "$cgraph" | grep -c 'ISLAND skills/')"
printf '{"corpus_exclude": []}\n' > "$CORP/wiki.config.json"
optin=$($Q --root "$CORP" --limit 10 widget calibration | grep -c 'skills/')
assert "an empty corpus_exclude opts tooling back in" "1" "$optin"
cgraph=$(python3 "$H/lint-core.py" "$CORP" 2>&1)
assert_contains "and the fixture can show it: opted in, the linked tooling page is an island" \
  "  ISLAND skills/tooling/guide.md (has incoming links, but no path from KNOWLEDGE.md)" "$cgraph"
rm -rf "$CORP"

finish
