#!/usr/bin/env bash
# wiki-query: supersede down-ranking, the labelled retrieval eval, default/detail/JSON output, filters, backlinks, atomic catalog writes, nested-wiki --since, Snowball stems.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- query: superseded/archived pages are down-ranked, not just equally-matched ---"
DR="$(mktemp -d)/wiki"
mkdir -p "$DR"/{concepts,archive}
git -C "$DR" init -q
git -C "$DR" config user.name test
git -C "$DR" config user.email test@example.invalid
cat > "$DR/concepts/live.md" <<'EOF'
---
type: concept
title: Zephyr Calibration Notes
---
This page covers the zephyr calibration approach we use today across every
downstream deployment and keep current going forward without exception.
EOF
cat > "$DR/concepts/old.md" <<'EOF'
---
type: concept
title: Zephyr Calibration Notes (old)
superseded_by: concepts/live.md
---
zephyr calibration zephyr calibration zephyr calibration zephyr calibration
zephyr calibration
EOF
cat > "$DR/archive/ancient.md" <<'EOF'
---
type: concept
title: Ancient Zephyr Notes
---
zephyr calibration zephyr calibration zephyr calibration
EOF
git -C "$DR" add -A >/dev/null 2>&1
git -C "$DR" commit -qm seed
drout=$($Q --root "$DR" --limit 10 zephyr calibration)
drtop=$(printf '%s\n' "$drout" | head -1 | awk '{print $2}')
assert "the live page outranks the superseded page by default" "concepts/live.md" "$drtop"
assert_contains "the superseded page is tagged in output" "[superseded]" "$drout"
assert_contains "the archived page is tagged in output" "[archive]" "$drout"
printf '{"superseded_downrank": 1.0}\n' > "$DR/wiki.config.json"
puredr=$($Q --root "$DR" --limit 10 zephyr calibration)
puretop=$(printf '%s\n' "$puredr" | head -1 | awk '{print $2}')
assert "superseded_downrank: 1.0 restores pure BM25 order" "concepts/old.md" "$puretop"
printf '{"superseded_downrank": 0}\n' > "$DR/wiki.config.json"
assert "superseded_downrank: 0 excludes stale pages" "(no matches)" "$($Q --root "$DR" ancient)"
rm -rf "$(dirname "$DR")"

echo "--- query: labelled retrieval eval (tests/search-eval) ---"
# A committed fixture wiki and labelled questions (title, stemming, acronym, paraphrase and
# title-vs-body cases). The floors are the measured scores: a ranking change that loses recall
# or MRR fails here. Raise them when a change measurably helps.
SE="$(mktemp -d)/wiki"
cp -R "$ROOT/tests/search-eval/wiki" "$SE"
git -C "$SE" init -q
git -C "$SE" add -A >/dev/null 2>&1
GIT_COMMITTER_DATE=2025-01-01T00:00:00 git -C "$SE" -c user.name=t -c user.email=t@t commit -qm seed
seval=$(python3 "$CORE/bin/wiki-eval" --root "$SE" --cases "$ROOT/tests/search-eval/cases.json" \
  --k 5 --min-recall 0.95 --min-mrr 0.90); rc=$?
printf '%s\n' "$seval" | head -1
assert "labelled eval meets its recall@5 and MRR floors" "0" "$rc"
# --query-tool may name an older wiki-query whose stdout carries lines under each result; only
# score rows are ranks. This stand-in prints the expected page second, with detail lines between.
FQ="$(mktemp -d)"
cat > "$FQ/fake-query" <<'PYEOF'
print("  9.00  concepts/other.md [concept]  Other")
print("        L3 [Intro]: some line")
print("        matched: title other")
print("  4.00  concepts/release-train.md [concept]  Release Train")
print("(3 more matching pages; raise --limit or narrow with --type, --path or --since)")
PYEOF
printf '[{"query": "release train", "expected": ["concepts/release-train.md"]}]\n' > "$FQ/cases.json"
assert "--query-tool reads score rows only (expected page at rank 2)" "cases=1 recall@5=1.000 mrr=0.500" \
  "$(python3 "$CORE/bin/wiki-eval" --root "$SE" --cases "$FQ/cases.json" --query-tool "$FQ/fake-query" | head -1)"
rm -rf "$FQ"

echo "--- query: default rows, --detail, JSON, filters, links ---"
# The default stdout is one ranked row per result and nothing else, so `awk '{print $2}'`
# reads paths; the snippet, reasons and omitted count are opt-in with --detail.
out=$($Q --root "$SE" --limit 1 how are releases deployed)
assert "stemming: 'deployed' and 'releases' find the release page" "concepts/release-train.md" \
  "$(printf '%s\n' "$out" | head -1 | awk '{print $2}')"
assert "default output is one row per result, nothing else" "1" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
assert "default output pipes to one path" "concepts/release-train.md" \
  "$($Q --root "$SE" --limit 1 release train | awk '{print $2}')"
detail=$($Q --root "$SE" --detail --limit 1 how are releases deployed)
assert_contains "--detail shows the best line, numbered, under its heading" \
  "[How a deploy happens]:" "$detail"
assert_contains "--detail says which fields matched which words" "matched: title releases" "$detail"
assert_contains "--detail says how many matches the limit left out" "more matching pages" "$detail"
brief=$($Q --root "$SE" --brief --limit 3 release train)
assert "--brief prints one line per result and no omitted count" "3" "$(printf '%s\n' "$brief" | wc -l | tr -d ' ')"
assert "--brief prints no snippet lines" "0" "$(printf '%s\n' "$brief" | grep -c 'matched:')"
top=$($Q --root "$SE" --limit 1 cooldown projects | head -1 | awk '{print $2}')
assert "a hyphenated word also matches joined" "initiatives/cooldown-2026-winter.md" "$top"
printf -- '---\ntype: concept\ntitle: Stamp fields\n---\nThe tool writes ready_at when the step is set.\n' > "$SE/concepts/stamp-fields.md"
printf -- '---\ntype: concept\ntitle: Getting ready\n---\nReady at nine. Ready or not. Be ready at the gate, ready at last, ready.\n' > "$SE/concepts/getting-ready.md"
git -C "$SE" add concepts/stamp-fields.md concepts/getting-ready.md
top=$($Q --root "$SE" --limit 1 ready_at | head -1 | awk '{print $2}')
assert "an underscored identifier ranks the page that contains it whole" "concepts/stamp-fields.md" "$top"
git -C "$SE" rm -q -f concepts/stamp-fields.md concepts/getting-ready.md
for n in 1 2 3; do printf -- '---\ntype: concept\ntitle: Settings notes %s\n---\nSettings file notes: settings, file, settings file, a file of settings.\n' "$n" > "$SE/concepts/settings-$n.md"; done
printf -- '---\ntype: concept\ntitle: Team layout\n---\nWho sits where, floor by floor, desk by desk, and which rooms can be booked for a visit by\nanother office. Seating overrides live in settings.file.json beside the floor plan.\n' > "$SE/concepts/team-layout.md"
git -C "$SE" add concepts
out=$($Q --root "$SE" --limit 3 settings.file 2>&1)
assert_contains "a typed identifier the first ranked pages lack, and another page has, is flagged" \
  'note: none of the first 3 ranked pages contains "settings.file" as typed; 1 other page(s) contain it, most often concepts/team-layout.md' "$out"
assert "the note goes to stderr, so stdout stays one row per result" "3" "$($Q --root "$SE" --limit 3 settings.file 2>/dev/null | wc -l | tr -d ' ')"
printf -- '---\ntype: concept\ntitle: Tool config\n---\nWho sits where, floor by floor, desk by desk, and which rooms can be booked for a visit by\nanother office. Done. Next, the hooks are read from settings.json at start.\n' > "$SE/concepts/tool-config.md"
for n in 1 2 3; do printf -- '---\ntype: concept\ntitle: Desk notes %s\n---\nThe settings are kept as json.\n' "$n" > "$SE/concepts/json-$n.md"; done
git -C "$SE" add concepts
out=$($Q --root "$SE" --limit 3 settings.json 2>&1)
assert "a dotted name ranks the page that contains it whole" "concepts/tool-config.md" "$(printf '%s\n' "$out" | head -1 | awk '{print $2}')"
assert "no note when the dotted name's page ranks first" "0" "$(printf '%s\n' "$out" | grep -c '^note:')"
assert_contains "a dotted name's parts still match alone" "concepts/tool-config.md" "$($Q --root "$SE" --limit 5 json 2>/dev/null)"
git -C "$SE" rm -q -f concepts/tool-config.md concepts/json-1.md concepts/json-2.md concepts/json-3.md
git -C "$SE" rm -q -f concepts/settings-1.md concepts/settings-2.md concepts/settings-3.md
assert "no note when a first ranked page contains the identifier" "0" "$($Q --root "$SE" --limit 3 settings.file 2>&1 | grep -c '^note:')"
git -C "$SE" rm -q -f concepts/team-layout.md
printf -- '---\ntype: concept\ntitle: Queue names\n---\nThe job is called warm-up_task in the scheduler.\n' > "$SE/concepts/queue-names.md"
printf -- '---\ntype: concept\ntitle: Flags\n---\nThe unseen_at stamp is internal. The switch is on/off only.\n' > "$SE/concepts/flags.md"
printf -- '---\ntype: concept\ntitle: Stamps\n---\nDesk notes, floor by floor, with a long preamble about rooms and lifts and bookings.\nThe seen_at stamp is written on read.\n' > "$SE/concepts/stamps.md"
git -C "$SE" add concepts
assert_contains "a hyphenated word beside an underscore still matches joined" "concepts/queue-names.md" "$($Q --root "$SE" --limit 3 warmup)"
assert "an identifier inside a longer one is not an occurrence" "concepts/stamps.md" "$($Q --root "$SE" --limit 1 seen_at | awk '{print $2}')"
assert_contains "a typed identifier is noted even when nothing ranks" 'note: no page ranked for "on/off" as typed; 1 page(s) contain it, most often concepts/flags.md' "$($Q --root "$SE" on/off 2>&1)"
git -C "$SE" rm -q -f concepts/queue-names.md concepts/flags.md concepts/stamps.md
js=$($Q --root "$SE" --json --limit 2 error budget burn)
jtop=$(printf '%s' "$js" | python3 -c 'import json,sys; r=json.load(sys.stdin)["results"][0]; print(r["path"], r["line"], r["heading"], ",".join(sorted(r["matched"])))')
assert "--json carries path, line, heading and matched fields" \
  "concepts/error-budget.md 9 Error Budget body,title" "$jtop"
jmore=$(printf '%s' "$js" | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r["more"] > 0, len(r["results"]))')
assert "--json reports how many matches it left out" "True 2" "$jmore"
pth=$($Q --root "$SE" --path reference/ --path decisions calendar sync database | awk '{print $2}' | cut -d/ -f1 | sort -u | tr '\n' ' ')
assert "--path keeps pages under the named folders" "decisions reference " "$pth"
since=$($Q --root "$SE" --since 2026-09-01 --limit 50 release train | awk '{print $2}' | sort | tr '\n' ' ')
assert_contains "--since keeps a page dated after the date" "concepts/on-call-rotation.md" "$since"
assert "--since drops a page dated before it" "0" "$(printf '%s' "$since" | grep -c 'concepts/release-train.md')"
assert "--since rejects a malformed date" "2" "$($Q --root "$SE" --since 'last week' x >/dev/null 2>&1; echo $?)"
# Exact title and alias matching reads the whole query, stop words included.
printf -- '---\ntype: entity\ntitle: IT\n---\nThe team that runs laptops and accounts.\n' > "$SE/entities/it.md"
printf -- '---\ntype: concept\ntitle: Call Rotation\n---\nCall rotation call rotation for the support desk phones.\n' \
  > "$SE/concepts/call-rotation.md"
# a page with no frontmatter date is dated by its last commit
printf -- '---\ntype: notes\ntitle: Undated train note\n---\nThe release train needs a new captain rota.\n' \
  > "$SE/notes/undated.md"
# blank and comment lines may sit inside a block list
printf -- '---\ntype: notes\ntitle: Linker\ntags:\n\n  # kinds\n  - linking\n  - wikilinks\n---\nSee [[Release Train]] and [[service-level-objectives|our SLOs]].\nAlso [[Widgets, Inc.]] and [[Acme, Ltd.]].\n' \
  > "$SE/notes/linker.md"
printf -- '---\ntype: entity\ntitle: Widget Maker\naliases:\n  - "Widgets, Inc."\n---\nMakes widgets.\n' \
  > "$SE/entities/widget-maker.md"
printf -- '---\ntype: entity\ntitle: Anvil Maker\naliases: ["Acme, Ltd.", Acme]\n---\nMakes anvils.\n' \
  > "$SE/entities/anvil-maker.md"
printf -- "---\ntype: concept\ntitle: Guides\naliases: [Engineer's Guide, Operator Guide]\n---\nHow to read the guides.\n" \
  > "$SE/concepts/guides.md"
# a link inside a fence or inline code is an example, not a link; an anchored link is a link
printf -- '---\ntype: notes\ntitle: Syntax notes\n---\nWrite `[[Release Train]]` to link.\n\n```\n[[Release Train]]\n```\n' \
  > "$SE/notes/syntax.md"
# a double-backtick span, and a four-backtick fence holding a three-backtick example
printf -- '---\ntype: notes\ntitle: More syntax\n---\nType ``a `tick` then [[Release Train]]`` inline.\n\n````md\n```\nnot a close\n```\n[[Release Train]]\n````\n' \
  > "$SE/notes/syntax2.md"
printf -- '---\ntype: notes\ntitle: Anchored\n---\nRead [[concepts/release-train#How a deploy happens|the guide]] first.\n' \
  > "$SE/notes/anchored.md"
git -C "$SE" add -A >/dev/null 2>&1
GIT_COMMITTER_DATE=2030-01-02T00:00:00 git -C "$SE" -c user.name=t -c user.email=t@t commit -qm later
assert "an exact title of stop words still matches" "entities/it.md" "$($Q --root "$SE" --limit 1 IT | awk '{print $2}')"
assert "the exact-title bonus reads the whole query" "concepts/on-call-rotation.md" \
  "$($Q --root "$SE" --limit 1 On Call Rotation | awk '{print $2}')"
since=$($Q --root "$SE" --since 2029-12-01 --limit 50 release train | awk '{print $2}' | sort | tr '\n' ' ')
assert "--since dates a page without a frontmatter date by git" "notes/anchored.md notes/linker.md notes/syntax.md notes/syntax2.md notes/undated.md " "$since"
assert "a block-list tag after a blank line filters like a flow-list tag" "notes/linker.md" \
  "$($Q --root "$SE" --tag wikilinks release | awk '{print $2}')"
assert_contains "a quoted block-list alias keeps its comma" "notes/linker.md" \
  "$($Q --root "$SE" --backlinks 'Widgets, Inc.')"
assert_contains "a quoted flow-list alias keeps its comma" "notes/linker.md" \
  "$($Q --root "$SE" --backlinks 'Acme, Ltd.')"
assert "an apostrophe inside a plain flow alias does not swallow the next one" "concepts/guides.md" \
  "$($Q --root "$SE" --backlinks 'Operator Guide' --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["page"])')"
bl=$($Q --root "$SE" --backlinks concepts/release-train.md)
assert_contains "--backlinks finds a relative Markdown link" "entities/orrery-web.md" "$bl"
assert_contains "--backlinks finds a [[wikilink]] by title" "notes/linker.md" "$bl"
assert "--backlinks prints one row per page" "$(printf '%s\n' "$bl" | grep -c '^[a-z]')" \
  "$(printf '%s\n' "$bl" | wc -l | tr -d ' ')"
assert "--backlinks skips links in code" "0" "$(printf '%s\n' "$bl" | grep -c 'notes/syntax.md')"
assert "--backlinks pairs backtick runs and fence lengths (CommonMark)" "0" \
  "$(printf '%s\n' "$bl" | grep -c 'notes/syntax2.md')"
assert_contains "--backlinks names a page by file name or title too" "notes/linker.md" \
  "$($Q --root "$SE" --backlinks 'Service Level Objectives')"
bld=$($Q --root "$SE" --backlinks concepts/release-train.md --detail)
assert_contains "--backlinks --detail shows the linking line" "L10: See [[Release Train]]" "$bld"
assert_contains "--backlinks --detail shows an anchored, labelled link's line" \
  "L5: Read [[concepts/release-train#How a deploy happens|the guide]]" "$bld"
assert "--backlinks on an unknown page exits 2" "2" \
  "$($Q --root "$SE" --backlinks no-such-page >/dev/null 2>&1; echo $?)"
nb=$($Q --root "$SE" --neighbors --limit 1 escalation pager)
assert_contains "--neighbors adds a page linking to a hit" "linked from concepts/on-call-rotation.md" "$nb"
# the catalog is published whole: a new file replaces the old one, never rewritten in place
ino1=$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_ino)' "$SE/catalog.tsv")
printf -- '---\ntype: notes\ntitle: Catalog trigger\n---\nA new row.\n' > "$SE/notes/trigger.md"
git -C "$SE" add notes/trigger.md
$Q --root "$SE" --catalog >/dev/null
ino2=$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_ino)' "$SE/catalog.tsv")
assert "the catalog is replaced atomically, not truncated in place" "yes" "$([ "$ino1" != "$ino2" ] && echo yes || echo no)"
assert "the catalog write leaves no temporary file" "0" "$(ls -a "$SE" | grep -c 'catalog.*tmp')"
# a query killed between writing the temporary catalog and renaming it leaves the file behind;
# it must sit where `git add -A` (the auto-save) never sees it
printf -- '---\ntype: notes\ntitle: Catalog trigger two\n---\nAnother row.\n' > "$SE/notes/trigger2.md"
git -C "$SE" add notes/trigger2.md
WQ="$CORE/bin/wiki-query" python3 - "$SE" <<'PYEOF'
import os, runpy, sys
os.replace = lambda *a: os._exit(9)          # die before the rename, like a killed query
sys.argv = ["wiki-query", "--root", sys.argv[1], "--catalog"]
runpy.run_path(os.environ["WQ"], run_name="__main__")
PYEOF
assert "a killed catalog write leaves its temporary file behind (the test's premise)" "1" \
  "$(find "$SE" -name '*catalog*.tmp' | head -1 | grep -c .)"
assert "a leftover catalog temporary file stays out of the auto-save" "0" \
  "$(git -C "$SE" ls-files --others --exclude-standard | grep -c 'catalog.*tmp')"
rm -rf "$(dirname "$SE")"

echo "--- query: --since in a wiki that is a repository subdirectory ---"
NW="$(mktemp -d)"
mkdir -p "$NW/docs/wiki/notes"
printf -- '---\ntype: notes\ntitle: Nested train note\n---\nThe release train in a nested wiki.\n' \
  > "$NW/docs/wiki/notes/nested.md"
git -C "$NW" init -q && git -C "$NW" add -A >/dev/null 2>&1
GIT_COMMITTER_DATE=2030-01-02T00:00:00 git -C "$NW" -c user.name=t -c user.email=t@t commit -qm seed
assert "--since reads git dates for a nested wiki" "notes/nested.md" \
  "$($Q --root "$NW/docs/wiki" --since 2029-12-01 release train | awk '{print $2}')"
rm -rf "$NW"

echo "--- query: stems follow Snowball English 3.0.0 ---"
stems=$(python3 - "$CORE/bin/wiki-query" <<'PYEOF'
import runpy, sys
stem = runpy.run_path(sys.argv[1])["stem"]
words = "eveningly evening exceedly proceeding innings dying hoping hopping falling generously deployed skis skies"
print(" ".join(stem(w) for w in words.split()))
PYEOF
)
assert "Porter2 stems match the Snowball 3.0.0 rules" \
  "even evening exceed proceed inning die hope hop fall generous deploy skis sky" "$stems"
# a sample of Snowball's own English test vocabulary (BSD; notice in the file)
vec=$(python3 - "$CORE/bin/wiki-query" "$ROOT/tests/fixtures/snowball-english-3.0.0.tsv" <<'PYEOF'
import runpy, sys
stem = runpy.run_path(sys.argv[1])["stem"]
pairs = [l.rstrip("\n").split("\t") for l in open(sys.argv[2], encoding="utf-8") if l.strip() and not l.startswith("#")]
bad = [f"{w}->{stem(w)}!={e}" for w, e in pairs if stem(w) != e]
print(len(pairs), len(bad), *bad[:5])
PYEOF
)
assert "stems match the Snowball 3.0.0 test vocabulary sample" "1064 0" "$vec"

finish
