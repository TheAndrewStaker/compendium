#!/usr/bin/env bash
# OKF v0.3 fields stored natively in the working wiki: the readers (sources, generated,
# verified, each with its legacy fallback), wiki-fm's writers, the rubber-stamp check on
# generated.at, and `wiki lint --fix` migrating a wiki on the pre-OKF keys.
# Sourced setup (tests/lib.sh) gives CORE, H, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- readers: OKF first, legacy fallback ---"
r=$(cd "$H" && python3 - <<'PY'
import wikilib as w
fm = 'type: notes\nsources:\n  - resource: "../sources/a.md"\n    title: A\n  - {resource: "https://x.y/z", id: z}\n  - "repo X, docs handoff"\ngenerated: {by: "process:compendium", at: "2026-12-01T10:00:00Z"}\nverified:\n  - {by: "human:sam", at: "2026-11-01"}\n  - by: "process:compendium"\n    at: "2026-12-02T09:00:00Z"\ntags: [a]'
print(w.fm_sources(fm))
print(w.changed_on(fm), w.verified_on(fm), w.checked_on(fm))
legacy = 'synthesized_from: [../a.md, https://b]\ntimestamp: 2025-01-01\nreviewed: 2025-02-02'
print(w.fm_sources(legacy), w.changed_on(legacy), w.verified_on(legacy))
print(w.changed_on('generated:\n  by: x\n  at: 2026-03-04\ntitle: t'))
print(w.fm_sources('synthesized_from: "Manual sections 3.2.1, 19.3, 19.8.3.3 + forum thread"'))
print(w.fm_sources('synthesized_from: ../a.md, notes.txt, https://b.c'))
PY
)
assert_contains "sources: every entry's resource, free text kept" \
  "['../sources/a.md', 'https://x.y/z', 'repo X, docs handoff']" "$r"
assert_contains "generated.at and the newest verified[].at" "2026-12-01 2026-12-02 2026-12-02" "$r"
assert_contains "legacy keys still read" "['../a.md', 'https://b'] 2025-01-01 2025-02-02" "$r"
assert_contains "a block-mapping generated reads" "2026-03-04" "$r"
assert_contains "section numbers in a citation are not split off as files" \
  "['Manual sections 3.2.1, 19.3, 19.8.3.3 + forum thread']" "$r"
assert_contains "comma-separated locators still split" "['../a.md', 'notes.txt', 'https://b.c']" "$r"

OW="$(mktemp -d)/wiki"
mkdir -p "$OW/concepts"
cat > "$OW/concepts/a.md" <<'EOF'
---
type: concept
title: A
timestamp: 2025-01-01
reviewed: 2025-02-01
synthesized_from:
  - ../sources/s.md
  - https://example.com/x
  - repo X, docs/_private handoff
---
Body.
EOF
printf -- '---\ntype: concept\ntitle: B\ngenerated: {by: "process:compendium", at: "2026-01-01"}\n---\nAlready native.\n' > "$OW/concepts/b.md"
git -C "$OW" init -q; git -C "$OW" config user.name t; git -C "$OW" config user.email t@t
git -C "$OW" add -A; git -C "$OW" commit -qm base --no-verify

echo "--- lint --fix migrates the pre-OKF keys, frontmatter only ---"
out=$(python3 "$H/lint-fix.py" --dry-run "$OW")
assert_contains "a dry run names the page" "FIXED okf concepts/a.md -> OKF v0.3 fields (dry run)" "$out"
assert "and writes nothing" "1" "$(grep -c '^timestamp:' "$OW/concepts/a.md")"
python3 "$H/lint-fix.py" "$OW" >/dev/null
a=$(cat "$OW/concepts/a.md")
assert_contains "timestamp becomes generated" 'generated: {by: "process:compendium", at: "2025-01-01"}' "$a"
assert_contains "reviewed becomes verified" 'verified: {by: "process:compendium", at: "2025-02-01"}' "$a"
assert_contains "synthesized_from becomes sources" 'sources:
  - resource: "../sources/s.md"
  - resource: "https://example.com/x"
  - resource: "repo X, docs/_private handoff"' "$a"
assert "no legacy key is left" "0" "$(grep -cE '^(timestamp|reviewed|synthesized_from):' "$OW/concepts/a.md")"
assert "the body is untouched" "Body." "$(tail -1 "$OW/concepts/a.md")"
assert "an already-native page gains only its review date" "0" "$(git -C "$OW" diff -U0 -- concepts/b.md | grep -E '^[+-][^+-]' | grep -vc '^+stale_after: ')"
assert "a second run changes nothing" "FIXES=0" "$(python3 "$H/lint-fix.py" "$OW" | tail -1)"
out=$(python3 "$H/rubber-stamp.py" "$OW")
assert_contains "a migration is not a rubber stamp" "RUBBER-STAMP=0" "$out"
git -C "$OW" add -A; git -C "$OW" commit -qm migrate --no-verify

echo "--- inherited GIT_DIR/GIT_WORK_TREE never reach a fixture's git calls ---"
DECOY="$(mktemp -d)/decoy"; mkdir -p "$DECOY"; echo x > "$DECOY/f"
git -C "$DECOY" init -q; git -C "$DECOY" add -A
git -C "$DECOY" -c user.name=d -c user.email=d@d commit -qm decoy
echo y > "$DECOY/untracked"
w=$(GIT_DIR="$DECOY/.git" GIT_WORK_TREE="$DECOY" GIT_INDEX_FILE="$DECOY/.git/index" \
  bash -c 'source "$1/tests/lib.sh"; printf "%s" "$W"' _ "$ROOT" 2>/dev/null)
assert "the caller's repository gains no commit" "1" "$(git -C "$DECOY" rev-list --count HEAD)"
assert "and no local author" "" "$(git -C "$DECOY" config --local user.name)"
assert "the fixture wiki got its own commit" "1" "$(git -C "$w" rev-list --count HEAD 2>/dev/null)"
rm -rf "$(dirname "$DECOY")" "$(dirname "$w")"

echo "--- lint --fix: a folded list of paths converts; a folded sentence is left ---"
FW="$(mktemp -d)/wiki"; mkdir -p "$FW/concepts"
printf -- '---\ntype: concept\ntitle: F\nsynthesized_from: >-\n  ../sources/a.vtt,\n  https://example.com/b, ../c.md\n---\nBody.\n' > "$FW/concepts/f.md"
printf -- '---\ntype: concept\ntitle: G\nsynthesized_from: >-\n  the March thread, and\n  a call with the vendor\n---\nBody.\n' > "$FW/concepts/g.md"
git -C "$FW" init -q; git -C "$FW" config user.name t; git -C "$FW" config user.email t@t
git -C "$FW" add -A; git -C "$FW" commit -qm base --no-verify
out=$(python3 "$H/lint-fix.py" "$FW")
assert_contains "the page left behind is named" "LEFT okf concepts/g.md (synthesized_from:" "$out"
assert_contains "a folded list of paths becomes sources" 'sources:
  - resource: "../sources/a.vtt"
  - resource: "https://example.com/b"
  - resource: "../c.md"' "$(cat "$FW/concepts/f.md")"
assert "a folded sentence is left for a person" "1" "$(grep -c '^synthesized_from:' "$FW/concepts/g.md")"
printf -- '---\ntype: concept\ntitle: H\nsynthesized_from: |\n  ../a.md\n  ../b.md\n---\nBody.\n' > "$FW/concepts/h.md"
printf -- '---\ntype: concept\ntitle: I\nsynthesized_from: >-\n  https://example.com/a,b, ../c.md\n---\nBody.\n' > "$FW/concepts/i.md"
git -C "$FW" add -A; git -C "$FW" commit -qm more --no-verify
out=$(python3 "$H/lint-fix.py" "$FW")
assert_contains "one path per line with no commas is left, not merged" "LEFT okf concepts/h.md (synthesized_from:" "$out"
assert_contains "a URL holding a comma is left, not split" "LEFT okf concepts/i.md (synthesized_from:" "$out"
assert "neither page gained sources" "0" "$(cat "$FW/concepts/h.md" "$FW/concepts/i.md" | grep -c '^sources:')"
printf -- '---\ntype: concept\ntitle: J\nsynthesized_from: >-\n  https://example.invalid/lookup?id=1,\n---\nBody.\n' > "$FW/concepts/j.md"
printf -- '---\ntype: concept\ntitle: K\nsynthesized_from: >-\n  Makefile, README\n---\nBody.\n' > "$FW/concepts/k.md"
git -C "$FW" add -A; git -C "$FW" commit -qm folded-edge --no-verify
out=$(python3 "$H/lint-fix.py" "$FW")
assert_contains "a trailing comma that may belong to the URL is left" "LEFT okf concepts/j.md (synthesized_from:" "$out"
assert_contains "names the reader would merge are left" "LEFT okf concepts/k.md (synthesized_from:" "$out"
assert "neither gained sources" "0" "$(cat "$FW/concepts/j.md" "$FW/concepts/k.md" | grep -c '^sources:')"
# The migrate verifier catches a dropped terminal comma.
git -C "$FW" tag folded-base
printf -- '---\ntype: concept\ntitle: J\nsources:\n  - resource: "https://example.invalid/lookup?id=1"\n---\nBody.\n' > "$FW/concepts/j.md"
git -C "$FW" add -A; git -C "$FW" commit -qm lossy --no-verify
out=$(python3 - "$CORE/bin/wiki-migrate" "$FW" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("wm", sys.argv[1])
spec = importlib.util.spec_from_loader("wm", loader)
wm = importlib.util.module_from_spec(spec); loader.exec_module(wm)
print(wm.check_frontmatter(sys.argv[2], "folded-base", ["concepts/j.md"]))
PY
)
assert_contains "the verifier reports the lost comma" "concepts/j.md: 1 value(s) under renamed keys missing" "$out"

echo "--- wiki-fm: verified records a re-check without moving generated ---"
python3 "$CORE/bin/wiki-fm" set "$OW/concepts/a.md" verified=now >/dev/null
a=$(cat "$OW/concepts/a.md")
assert_contains "verified is now, by this process" "verified: {by: \"process:compendium\", at: \"$(date -u +%Y-%m-%d)T" "$a"
assert_contains "generated is unchanged" 'generated: {by: "process:compendium", at: "2025-01-01"}' "$a"
python3 "$CORE/bin/wiki-fm" set "$OW/concepts/a.md" verified=2026-13-01 >/dev/null 2>&1; rc=$?
assert "an impossible date is refused" "1" "$rc"
python3 "$CORE/bin/wiki-fm" set "$OW/concepts/a.md" reviewed=2026-03-01 >/dev/null
assert_contains "the legacy reviewed= is an alias of verified" 'verified: {by: "process:compendium", at: "2026-03-01"}' \
  "$(cat "$OW/concepts/a.md")"
assert "and writes no reviewed key" "0" "$(grep -c '^reviewed:' "$OW/concepts/a.md")"
printf '{"okf": {"actor": "process:team-wiki"}}\n' > "$OW/wiki.config.json"
python3 "$CORE/bin/wiki-fm" set "$OW/concepts/a.md" verified=now >/dev/null
assert_contains "okf.actor names the verifier" '{by: "process:team-wiki"' "$(cat "$OW/concepts/a.md")"
assert_contains "beside the earlier actor's event (newest per actor)" '{by: "process:compendium", at: "2026-03-01"}' "$(cat "$OW/concepts/a.md")"
rm "$OW/wiki.config.json"
git -C "$OW" checkout -q -- concepts/a.md

echo "--- rubber stamp: moving generated.at with no body change ---"
python3 - "$OW/concepts/a.md" <<'PY'
import sys, re
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8", newline="\n").write(t.replace('at: "2025-01-01"', 'at: "2099-06-01"', 1))
PY
git -C "$OW" add concepts/a.md
out=$(python3 "$H/rubber-stamp.py" "$OW")
assert_contains "a generated.at bump with an untouched body is flagged" "RUBBER-STAMP concepts/a.md (generated 2025-01-01 -> 2099-06-01" "$out"
git -C "$OW" reset -q; git -C "$OW" checkout -q -- concepts/a.md

echo "--- stale-source reads native sources and clears on verified ---"
mkdir -p "$OW/sources"; printf 'v1\n' > "$OW/sources/s.md"
git -C "$OW" add -A; git -C "$OW" commit -qm src --no-verify
printf 'v2 changed\n' > "$OW/sources/s.md"
git -C "$OW" add -A; git -C "$OW" commit -qm "src v2" --no-verify
out=$(python3 "$H/stale-source.py" "$OW")
assert_contains "a change to a native source flags the page" "RE-CHECK concepts/a.md  (source ../sources/s.md" "$out"
rm -rf "$(dirname "$OW")"

echo "--- frontmatter a YAML parser rejects: reported when untouched, gated when written ---"
if python3 -c "import yaml" 2>/dev/null; then
  YW="$(mktemp -d)/wiki"
  python3 "$CORE/bin/wiki-scaffold" "$YW" >/dev/null 2>&1
  printf -- "---\ntype: concept\ntitle: \"Quoted\" then more\n---\nBody.\n" > "$YW/concepts/q.md"
  printf -- '---\ntype: concept\ntitle: Fine\n---\nSee [q](q.md).\n' > "$YW/concepts/fine.md"
  git -C "$YW" init -q; git -C "$YW" config user.name t; git -C "$YW" config user.email t@t
  git -C "$YW" add -A; git -C "$YW" commit -qm base --no-verify
  out=$(cd "$YW" && python3 "$H/lint-core.py" .)
  assert_contains "an untouched bad page is reported" "YAML-PARSE concepts/q.md (line 3" "$out"
  assert_contains "and does not block" "badyaml=0" "$out"
  printf 'More.\n' >> "$YW/concepts/q.md"; git -C "$YW" add concepts/q.md
  out=$(cd "$YW" && WIKI_CHECK_INDEX=1 python3 "$H/lint-core.py" .)
  assert_contains "a bad page this commit writes is gated, with the fix" \
    "BADYAML concepts/q.md (line 3: did not find expected key; a value starting with a quote must end with it" "$out"
  assert_contains "counted as a hard failure" "badyaml=1" "$out"
  git -C "$YW" reset -q; git -C "$YW" checkout -q -- concepts/q.md
  O="$(mktemp -d)/okf"
  err=$(python3 "$CORE/bin/wiki-okf" export "$YW" "$O" 2>&1 >/dev/null); rc=$?
  assert "the export still succeeds" "0" "$rc"
  assert_contains "naming the skipped page" "SKIPPED concepts/q.md" "$err"
  assert "the bad page is not in the bundle" "no" "$([ -e "$O/concepts/q.md" ] && echo yes || echo no)"
  assert "the good page is" "yes" "$([ -e "$O/concepts/fine.md" ] && echo yes || echo no)"
  out=$(python3 "$CORE/bin/wiki-query" --root "$O" fine 2>&1)
  assert_contains "search works on a folder git does not track (the bundle)" "concepts/fine.md" "$out"
  assert "and leaves no catalog in it" "no" "$([ -e "$O/catalog.tsv" ] && echo yes || echo no)"
  rm -rf "$(dirname "$YW")" "$(dirname "$O")"
else
  echo "SKIP  no PyYAML: the exact YAML check is off; the stdlib heuristic still runs"
fi

echo "--- trust: OKF tiers, current-verification rule, status, stale ---"
TW="$(mktemp -d)/wiki"; mkdir -p "$TW/concepts"
pg() { printf -- '---\ntype: concept\ntitle: %s\n%s\n---\nBody.\n' "$1" "$2" > "$TW/concepts/$1.md"; }
pg old   'generated: {by: "process:compendium", at: "2026-05-01"}
verified: {by: "human:sam", at: "2026-04-01"}'
pg human 'generated: {by: "process:compendium", at: "2026-05-01"}
verified: [{by: "process:compendium", at: "2026-05-02"}, {by: "human:sam", at: "2026-05-03T09:00:00Z"}]'
pg machine 'generated: {by: "process:compendium", at: "2026-05-01T10:00:00Z"}
verified: {by: "team:docs", at: "2026-05-01T10:00:00Z"}'
pg gone 'superseded_by: human.md
stale_after: 2020-01-01'
pg decided 'status: decided'
printf -- '---\ntitle: no type\n---\nx\n' > "$TW/concepts/untyped.md"
out=$(python3 "$CORE/bin/wiki-query" --root "$TW" --trust 2>&1)
assert_contains "a verification older than the last change does not count" "concepts/old.md  unverified" "$out"
assert_contains "a current human: verification is human-reviewed" "concepts/human.md  human-reviewed" "$out"
assert_contains "team: is machine-confirmed; equal instants count" "concepts/machine.md  machine-confirmed" "$out"
assert_contains "a superseded page is deprecated, and a passed stale_after is STALE" \
  "concepts/gone.md  unverified · deprecated · STALE" "$out"
assert_contains "an author status outside the enum is named, not called stable" "decided (not an OKF status)" "$out"
assert "an untyped page is not a concept and is not listed" "0" "$(printf '%s' "$out" | grep -c untyped)"
assert_contains "--unverified lists only those" "TRUST pages=3 unverified=3" \
  "$(python3 "$CORE/bin/wiki-query" --root "$TW" --unverified)"
assert_contains "--stale lists only those" "TRUST pages=1 unverified=1 stale=1" \
  "$(python3 "$CORE/bin/wiki-query" --root "$TW" --stale)"
assert_contains "a lapsed check is named, not hidden" "verified 2026-04-01, before its last change" \
  "$(printf '%s\n' "$out" | grep 'concepts/old.md')"
# Pages that disagree: named pages come back most trustworthy first (current status, tier, not
# stale, later generated), whatever order the agent cited them in.
pg newer 'generated: {by: "process:compendium", at: "2026-06-01"}'
ord=$(python3 "$CORE/bin/wiki-query" --root "$TW" --trust concepts/gone.md concepts/old.md \
  concepts/newer.md concepts/machine.md concepts/decided.md concepts/human.md 2>&1 | grep '^concepts/' | cut -d' ' -f1)
assert "most trustworthy first" "concepts/human.md concepts/machine.md concepts/newer.md concepts/old.md concepts/decided.md concepts/gone.md" \
  "$(printf '%s' "$ord" | tr '\n' ' ' | sed 's/ $//')"
assert_contains "the query skill follows that order and says so" "When cited pages disagree" \
  "$(cat "$CORE/skills/query/SKILL.md")"
rm -rf "$(dirname "$TW")"

echo "--- a new wiki is on OKF fields from the start ---"
NW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$NW" >/dev/null 2>&1
assert "no template page carries a legacy key" "" \
  "$(grep -rlE '^(timestamp|reviewed|synthesized_from):' "$NW" --include=*.md | grep -v '/hooks/\|/bin/' || true)"
assert_contains "notes require sources by default" '"notes": ["sources"]' "$(sed -n '/type_requirements/,/}/p' "$CORE/hooks/wikilib.py")"
rm -rf "$(dirname "$NW")"

finish
