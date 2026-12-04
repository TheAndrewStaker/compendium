#!/usr/bin/env bash
# NAV-ONLY: a content page that is linked, but only from navigation (an index.md, a landmark such
# as STATE.md, a journal or archive page); no other content page cites it. The orphan gate is met
# by one index line, so it shows a page can be found, not that the pages about its subject point
# to it. Advisory, never a gate unless budgeted; the per-page line is for pages this change writes;
# hooks/orphans.py lists them all; reflect takes up to 3 per pass. Also: a link from a page to
# itself is not a citation, so it no longer satisfies the orphan check.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

NW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$NW" --owner Tester >/dev/null
python3 "$CORE/bin/wiki-vendor" --install "$NW" >/dev/null
git -C "$NW" init -q; git -C "$NW" config user.name t; git -C "$NW" config user.email t@t
page() { # page <rel> <title> <body>
  mkdir -p "$NW/$(dirname "$1")"
  printf -- '---\ntype: concept\ntitle: %s\ndescription: A test page.\n---\n%s\n' "$2" "$3" > "$NW/$1"
}
page concepts/parent.md Parent "The parent topic."
page concepts/child.md Child "A lesson under [the parent](parent.md)."
printf -- '- [Parent](parent.md)\n- [Child](child.md)\n' >> "$NW/concepts/index.md"
git -C "$NW" add -A; git -C "$NW" commit -qm base --no-verify
core() { python3 "$H/lint-core.py" "$NW" 2>&1; }
count() { core | sed -n 's/.*navonly=\([0-9]*\).*/\1/p'; }

echo "--- the definition ---"
assert "a page linked only from its index is nav-only" "1" "$(count)"
assert "the parent, cited by a content page, is not" "0" "$(core | grep -c 'NAV-ONLY concepts/parent.md')"
assert "an unchanged page gets no per-page line (count only)" "0" "$(core | grep -c 'NAV-ONLY ')"
printf 'Edited.\n' >> "$NW/concepts/child.md"
assert_contains "a page this change writes gets the line" "NAV-ONLY concepts/child.md" "$(core)"
assert_contains "the line is conditional, never an order to link" "otherwise leave it" "$(core)"
git -C "$NW" checkout -q -- concepts/child.md

echo "--- negative control: a citing content link clears it, removing it brings it back ---"
printf 'See [the lesson](child.md), where the parent explains it.\n' >> "$NW/concepts/parent.md"
assert "cited from a content page -> 0" "0" "$(count)"
git -C "$NW" checkout -q -- concepts/parent.md
assert "citation removed -> 1 again" "1" "$(count)"

echo "--- navigation never counts as a citation ---"
printf '\n[child](concepts/child.md)\n' >> "$NW/STATE.md"
mkdir -p "$NW/journal" "$NW/archive"
printf -- '---\ntype: journal\ntitle: Day\n---\n[child](../concepts/child.md)\n' > "$NW/journal/2026-12-04.md"
printf -- '---\ntype: archive\ntitle: Old\n---\n[child](../concepts/child.md)\n' > "$NW/archive/2026-11.md"
git -C "$NW" add -A
assert "linked from index + STATE + journal + archive: still nav-only" "1" "$(count)"
git -C "$NW" reset -q --hard HEAD

echo "--- a self-link is no citation, and no longer passes the orphan check ---"
page concepts/selfish.md Selfish "Only [me](selfish.md)."
git -C "$NW" add -A
assert_contains "a page linking only to itself is an ORPHAN" "ORPHAN concepts/selfish.md" "$(core)"
assert "and not also nav-only" "0" "$(core | grep -c 'NAV-ONLY concepts/selfish.md')"
printf -- '- [Selfish](selfish.md)\n' >> "$NW/concepts/index.md"
git -C "$NW" add -A
assert "indexed, its self-link still does not count: nav-only" "2" "$(count)"
git -C "$NW" reset -q --hard HEAD

echo "--- left out: superseded pages, reflection logs, index pages ---"
page concepts/old.md Old "Old lesson."
python3 - "$NW/concepts/old.md" <<'PY'
import sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace("description: A test page.\n", "description: A test page.\nstatus: deprecated\nsuperseded_by: parent.md\n", 1))
PY
mkdir -p "$NW/analyses"
printf -- '---\ntype: analysis\ntitle: Reflection\nsources: []\n---\nA log.\n' > "$NW/analyses/reflection-2026-12-04.md"
printf -- '- [Old](old.md)\n' >> "$NW/concepts/index.md"
printf -- '- [Reflection](reflection-2026-12-04.md)\n' >> "$NW/analyses/index.md" 2>/dev/null || printf -- '- [Reflection](reflection-2026-12-04.md)\n' > "$NW/analyses/index.md"
git -C "$NW" add -A
assert "only the child is reported (not the superseded page, the reflection log, or an index)" "1" "$(count)"
git -C "$NW" reset -q --hard HEAD; git -C "$NW" clean -qfd

echo "--- a reflection log or a superseded page is no citer either ---"
mkdir -p "$NW/analyses"
printf -- '---\ntype: analysis\ntitle: Reflection\nsources: []\n---\n### [Child](../concepts/child.md)\n' > "$NW/analyses/reflection-2026-12-04.md"
page concepts/gone.md Gone "Replaced; see [child](child.md)."
python3 - "$NW/concepts/gone.md" <<'PY'
import sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace("description: A test page.\n", "description: A test page.\nstatus: deprecated\nsuperseded_by: parent.md\n", 1))
PY
printf -- '- [Gone](gone.md)\n' >> "$NW/concepts/index.md"
printf -- '- [Reflection](reflection-2026-12-04.md)\n' >> "$NW/analyses/index.md" 2>/dev/null || printf -- '- [Reflection](reflection-2026-12-04.md)\n' > "$NW/analyses/index.md"
git -C "$NW" add -A
assert "a log that scoped it, and a superseded page, leave it nav-only" "1" "$(count)"
printf 'Edited.\n' >> "$NW/concepts/child.md"
assert_contains "the line names the pages it links to, the first place to look" "it links to concepts/parent.md" "$(core | grep 'NAV-ONLY concepts/child.md')"
git -C "$NW" reset -q --hard HEAD; git -C "$NW" clean -qfd

echo "--- a citation from a nested folder resolves ---"
mkdir -p "$NW/notes/sub"
printf -- '---\ntype: notes\ntitle: Deep\nsources: []\n---\nApplies [the lesson](../../concepts/child.md).\n' > "$NW/notes/sub/deep.md"
printf -- '- [Deep](sub/deep.md)\n' >> "$NW/notes/index.md" 2>/dev/null || printf -- '- [Deep](sub/deep.md)\n' > "$NW/notes/index.md"
git -C "$NW" add -A
assert "cited via ../../ from notes/sub -> not nav-only" "0" "$(core | grep -c 'NAV-ONLY concepts/child.md'; true)"
nav=$(python3 "$H/orphans.py" "$NW" 2>&1 | sed -n '/^Nav-only/,/^Exempt/p')
assert "the child leaves the full list" "0" "$(printf '%s
' "$nav" | grep -c 'concepts/child.md')"
assert_contains "the new nested page, index-linked only, is in it" "notes/sub/deep.md" "$nav"
git -C "$NW" reset -q --hard HEAD; git -C "$NW" clean -qfd

echo "--- the summary, the full list, the budget ---"
out=$(bash "$H/lint.sh" "$NW" 2>&1); rc=$?
assert_contains "lint's summary carries the count" "nav-only:1" "$out"
assert "with no budget it never fails lint" "0" "$rc"
assert_contains "orphans.py lists every nav-only page" "concepts/child.md" "$(python3 "$H/orphans.py" "$NW" 2>&1 | sed -n '/^Nav-only/,/^Exempt/p')"
python3 - "$NW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p, encoding="utf-8"))
c.setdefault("advisory_budgets", {})["nav_only"] = 0
json.dump(c, open(p, "w", encoding="utf-8"), indent=2)
PY
out=$(bash "$H/lint.sh" "$NW" 2>&1); rc=$?
assert "a nav_only budget of 0 fails lint" "1" "$rc"
assert_contains "naming the budget" "BUDGET nav_only=" "$out"
assert_contains "and the pages behind it, though none is changed" "NAV-ONLY concepts/child.md" "$out"
git -C "$NW" checkout -q -- wiki.config.json
assert_contains "lint --rules lists it" "nav-only" "$(python3 "$H/lint.py" --rules 2>&1)"

echo "--- wiki-commit names a new nav-only page it commits (untracked until then) ---"
page concepts/fresh.md Fresh "A new lesson, with [a picture](pic.png) and [the parent](parent.md)."
printf 'png' > "$NW/concepts/pic.png"
printf -- '- [Fresh](fresh.md)\n' >> "$NW/concepts/index.md"
assert "plain lint cannot see the untracked page" "0" "$(bash "$H/lint.sh" "$NW" 2>&1 | grep -c 'NAV-ONLY concepts/fresh.md')"
git -C "$NW" config core.hooksPath hooks   # the gate wiki-setup installs
out=$(python3 "$CORE/bin/wiki-commit" --root "$NW" -m fresh concepts/fresh.md concepts/pic.png concepts/index.md 2>&1); rc=$?
assert "the commit succeeds: a note, not a gate" "0" "$rc"
assert_contains "wiki-commit prints its NAV-ONLY line" "NAV-ONLY concepts/fresh.md" "$out"
assert "the hint lists pages, not the picture" "0" "$(printf '%s\n' "$out" | grep 'NAV-ONLY concepts/fresh.md' | grep -c 'pic.png')"
git -C "$NW" reset -q --hard HEAD~1
git -C "$NW" config --unset core.hooksPath

echo "--- reflect takes it, until a re-check records it ---"
# --oldest 0: no longest-unchecked fill, so a page in scope is there because it is nav-only.
scope() { python3 "$H/reflect-scope.py" --oldest 0 "$NW" 2>&1; }
assert_contains "reflect-scope includes the nav-only page" "concepts/child.md" "$(scope)"
assert_contains "and marks it, so reflect asks the link question" "concepts/child.md  (nav-only)" "$(scope)"
assert "--cap 3: the nav quota takes no slot" "0" "$(python3 "$H/reflect-scope.py" --oldest 0 --cap 3 "$NW" 2>&1 | grep -c 'concepts/child.md')"
python3 "$CORE/bin/wiki-fm" set "$NW/concepts/child.md" verified=now >/dev/null 2>&1
assert "verified since its last change: out of reflect's scope" "0" "$(scope | grep -c 'concepts/child.md')"
assert "while lint still counts it" "1" "$(count)"
python3 - "$NW/concepts/child.md" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
s = re.sub(r'(?m)^verified:.*$', 'verified: {by: "process:compendium", at: "2026-01-01T00:00:00Z"}', s)
s = re.sub(r'(?m)^generated:.*$', '', s)
import datetime  # changed now (not due a calendar re-check), after the old verification
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
s = s.replace("description: A test page.\n", 'description: A test page.\ngenerated: {by: "process:compendium", at: "' + now + '"}\n', 1)
open(p, "w", encoding="utf-8").write(s)
PY
assert_contains "changed after that re-check: back in scope" "concepts/child.md" "$(scope)"
for n in 1 2 3 4; do page "concepts/n$n.md" "N$n" "Standalone topic number $n."; printf -- '- [N%s](n%s.md)\n' "$n" "$n" >> "$NW/concepts/index.md"; done
git -C "$NW" add -A; git -C "$NW" commit -qm more --no-verify
assert "five nav-only pages, the default quota still takes 3" "3" "$(scope | grep -c '(nav-only)')"
assert "--nav 0 turns it off" "0" "$(python3 "$H/reflect-scope.py" --oldest 0 --nav 0 "$NW" 2>&1 | grep -c 'concepts/child.md')"

echo "--- the skills say how to cite, and never to force a link ---"
assert_contains "wrap: cite it where it belongs" "Cite it where it belongs" "$(cat "$CORE/skills/wrap/SKILL.md")"
assert_contains "ingest: the same step" "Cite it where it belongs" "$(cat "$CORE/skills/ingest-source/SKILL.md")"
assert_contains "reflect: no bare Related line" 'Never propose a bare "Related:"' "$(cat "$CORE/skills/reflect/SKILL.md")"
rm -rf "$(dirname "$NW")"

finish
