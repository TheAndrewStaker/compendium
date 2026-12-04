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
# --nav 0: these concepts are linked only from their index, so they are NAV-ONLY and would take
# reflect's nav quota first (section 48 covers that); these checks are about the due queue.
S="python3 $H/reflect-scope.py --nav 0"
first=$($S --cap 3 "$RW" | grep '^  ')
assert "the longest-unchecked due page comes first" "  entities/e.md" "$(printf '%s\n' "$first" | head -1)"
assert "a dated record is not a re-check candidate" "0" "$($S "$RW" | grep -c 'decisions/d.md')"
only=$($S --type concept --cap 3 "$RW" | grep '^  ')
assert "--type concept keeps only concepts" "3" "$(printf '%s\n' "$only" | grep -c 'concepts/')"
assert "--cap 3 caps the pass" "3" "$(printf '%s\n' "$only" | wc -l | tr -d ' ')"
# a scope line is "  <path>" or "  <path>  (nav-only)": the path is the first field
for p in $(printf '%s\n' "$only" | sed 's/^ *//; s/ .*//'); do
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

echo "--- capture pointer: after a compaction or a /clear, once, at the loss point ---"
CW="$(mktemp -d)"; KW="$CW/wiki"; python3 "$CORE/bin/wiki-scaffold" "$KW" >/dev/null; git -C "$KW" init -q
TD="$CW/proj"; mkdir -p "$TD"
cat > "$TD/old.jsonl" <<'EOF'
{"type":"user","message":{"role":"user","content":"please remember the boiler pressure is 1.5 bar"}}
{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}
{"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>"}}
EOF
printf '{"type":"user","message":{"role":"user","content":"hi"}}\n' > "$TD/new.jsonl"
hook() { printf '%s' "$1" | WIKI_ROOT="$KW" bash "$H/session-status.sh" 2>&1; }
out=$(hook "{\"source\":\"compact\",\"transcript_path\":\"$TD/old.jsonl\"}")
assert_contains "after a compaction the agent is pointed at user-turns" "user-turns.py" "$out"
assert_contains "with its own transcript" "$TD/old.jsonl" "$out"
out=$(hook "{\"source\":\"startup\",\"transcript_path\":\"$TD/old.jsonl\"}")
assert "a normal start gets no pointer" "0" "$(printf '%s' "$out" | grep -c 'compacted or cleared')"
out=$(hook "{\"source\":\"clear\",\"transcript_path\":\"$TD/new.jsonl\"}")
assert_contains "after /clear it points at the transcript that ran /clear" "old.jsonl" "$out"
rm "$TD/old.jsonl"
out=$(hook "{\"source\":\"clear\",\"transcript_path\":\"$TD/new.jsonl\"}")
assert "a /clear with no earlier transcript gets no pointer" "0" "$(printf '%s' "$out" | grep -c 'compacted or cleared')"
printf '{"type":"user","message":{"role":"user","content":"please remember the boiler pressure is 1.5 bar"}}\n{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}\n' > "$TD/t.jsonl"
turns=$(python3 "$H/user-turns.py" "$TD/t.jsonl")
assert_contains "user-turns lists what the user typed" "boiler pressure is 1.5 bar" "$turns"
assert "and skips tool results" "0" "$(printf '%s' "$turns" | grep -c '"ok"')"
rm -rf "$CW"

echo "--- contract: changes to the template reach existing wikis as a report ---"
GW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$GW" >/dev/null; git -C "$GW" init -q
out=$(printf '{}' | WIKI_ROOT="$GW" bash "$H/session-status.sh" 2>&1)
assert "a freshly scaffolded wiki has the whole contract (no warning)" "0" "$(printf '%s' "$out" | grep -c 'contract:')"
python3 - "$GW/AGENTS.md" <<'PY'
import sys; p = sys.argv[1]; s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace("File durable findings as pages as you go", "File durable findings as pages"))
PY
out=$(printf '{}' | WIKI_ROOT="$GW" bash "$H/session-status.sh" 2>&1)
assert_contains "an older contract is reported at session start, naming the rule" "lacks 1 rule(s) of the current contract (File durable findings as pages as you go)" "$out"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$GW" 2>&1)
assert_contains "and by the engine refresh" "VENDOR-CONTRACT" "$out"
assert "which never edits the owner's file" "0" "$(grep -c 'as you go' "$GW/AGENTS.md")"
rm "$GW/AGENTS.md"
out=$(printf '{}' | WIKI_ROOT="$GW" bash "$H/session-status.sh" 2>&1)
assert_contains "a wiki with no contract is told to re-run wiki-setup" "this wiki has no AGENTS.md" "$out"
rm -rf "$(dirname "$GW")"

echo "--- corpus_exclude: an excluded file is not a page to lint either ---"
EW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$EW" >/dev/null; git -C "$EW" init -q
mkdir -p "$EW/gen"; printf 'generated, no frontmatter
' > "$EW/gen/out.md"
git -C "$EW" add -A
out=$(python3 "$H/lint-core.py" "$EW" 2>&1)
assert "without the exclusion it is flagged" "1" "$(printf '%s' "$out" | grep -c 'ORPHAN gen/out.md')"
python3 - "$EW/wiki.config.json" <<'PY2'
import json, sys; p = sys.argv[1]; c = json.load(open(p, encoding="utf-8"))
c["corpus_exclude"] = ["sources/", "commands/", "skills/", "hooks/", "gen/"]; json.dump(c, open(p, "w", encoding="utf-8"))
PY2
out=$(python3 "$H/lint-core.py" "$EW" 2>&1)
assert "excluded: no ORPHAN" "0" "$(printf '%s' "$out" | grep -c 'ORPHAN gen/out.md')"
assert "excluded: no NO type" "0" "$(printf '%s' "$out" | grep -c 'NO type: gen/out.md')"
rm -rf "$(dirname "$EW")"

echo "--- gate: every failing category is reported at once (one fix attempt must see them all) ---"
GW2="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$GW2" >/dev/null; python3 "$CORE/bin/wiki-vendor" --install "$GW2" >/dev/null
git -C "$GW2" init -q; git -C "$GW2" add -A; git -C "$GW2" -c user.name=t -c user.email=t@t commit -qm s --no-verify
printf -- '---
type: concept
title: E2E alpha
description: A test page.
---
Alpha. See [beta](e2e-beta.md).
' > "$GW2/concepts/e2e-alpha.md"
git -C "$GW2" add -A
out=$(cd "$GW2" && WIKI_CHECK_INDEX=1 WIKI_LINT_GATE_ONLY=1 python3 hooks/lint.py . 2>&1); rc=$?
assert "a broken link plus budget failures still exits 1" "1" "$rc"
assert_contains "the broken link is named" "BROKEN LINK concepts/e2e-alpha.md" "$out"
assert_contains "and, in the same run, the orphan" "ORPHAN concepts/e2e-alpha.md" "$out"
assert_contains "and the unindexed page" "UNINDEXED concepts/e2e-alpha.md" "$out"
assert_contains "one FAIL line names both reasons" "malformed YAML frontmatter; configured advisory budget exceeded" "$out"
rm -rf "$(dirname "$GW2")"

echo "--- skill texts ---"
R=$(cat "$CORE/skills/reflect/SKILL.md"); WR=$(cat "$CORE/skills/wrap/SKILL.md")
assert_contains "reflect records pages that still hold, with evidence" "Checked, still holds" "$R"
assert_contains "no evidence, no holds" "No evidence, no \"holds\"" "$R"
assert_contains "a ticked box is not a human review" "never \`--by human:\`" "$R"
assert_contains "small passes run inline" "Small pass (inline)" "$R"
assert_contains "an applied edit moves generated (OKF 5.2)" "wiki-fm stamp <page>" "$R"
assert "and is not also verified in the same run" "0" "$(printf '%s' "$R" | grep -c 'never move `generated` for it')"
AU=$(cat "$CORE/skills/audit/SKILL.md")
assert_contains "audit: a changed page is stamped, not verified" "do not record" "$AU"
assert_contains "audit: an unchanged, fully supported page is verified" "nothing changed, record" "$AU"
assert_contains "quoted proposals keep their links out of the gate" "in a code span" "$R"
assert_contains "a harness without subagents reviews inline, capped" "If the harness has no subagents" "$R"
assert_contains "reflect can take one type at a time" "--type concept" "$R"
assert_contains "wrap re-checks up to 3 stale pages on the session's subject" "mini re-check" "$WR"
assert_contains "superseding writes OKF's pair" "superseded_by:\` and \`status: deprecated\`" "$WR"

finish
