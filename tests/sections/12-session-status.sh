#!/usr/bin/env bash
# lint-history file, session-status.sh reflect nudge and lint-history delta. (The stalled-pull
# bound is in 33-session-status-pull.sh, which runs alone because it times wall-clock.)
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- lint.sh: appends a lint-history.tsv line every run ---"
RN="$(mktemp -d)/wiki"
mkdir -p "$RN"/{entities,concepts,analyses}
cat > "$RN/KNOWLEDGE.md" <<'EOF'
---
type: index
title: Index
---
[e](entities/index.md)
EOF
cat > "$RN/entities/index.md" <<'EOF'
---
type: index
title: Entities
---
EOF
cat > "$RN/STATE.md" <<'EOF'
---
type: state
title: State
---
## Focus
- fixture
EOF
git -C "$RN" init -q
git -C "$RN" -c user.name=t -c user.email=t@t add -A
git -C "$RN" -c user.name=t -c user.email=t@t commit -qm base >/dev/null
RNH="$RN/.git/compendium/lint-history.tsv"
bash "$H/lint.sh" "$RN" >/dev/null 2>&1
assert "lint-history.tsv is created on first run" "1" \
  "$([ -f "$RNH" ] && echo 1 || echo 0)"
assert "lint-history.tsv has one line after one run" "1" \
  "$(wc -l < "$RNH" | tr -d ' ')"
mkdir -p "$RN/notes"
cat > "$RN/notes/orphan.md" <<'EOF'
---
type: notes
title: Orphan
---
lonely
EOF
git -C "$RN" add -A
bash "$H/lint.sh" "$RN" >/dev/null 2>&1
assert "lint-history.tsv gets a second line on a second run" "2" \
  "$(wc -l < "$RNH" | tr -d ' ')"

echo "--- lint.sh: lint-history.tsv keeps only the newest 200 lines ---"
: > "$RNH"
for i in $(seq 205); do printf '2020-01-01T00:00:00Z\tfiller %d\n' "$i" >> "$RNH"; done
bash "$H/lint.sh" "$RN" >/dev/null 2>&1
assert "history is capped at 200 lines" "200" \
  "$(wc -l < "$RNH" | tr -d ' ')"
assert "the oldest filler lines are dropped, not the newest" "0" \
  "$(grep -c 'filler 1$' "$RNH")"

echo "--- session-status.sh: reflect maintenance nudge (disabled by default) ---"
rm -f "$RN/wiki.config.json"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert "no reflect nudge when reflect_nudge_days is unset" "0" "$(printf '%s' "$out" | grep -c 'maintenance: reflect')"

echo "--- session-status.sh: reflect maintenance nudge (never run) ---"
printf '{"reflect_nudge_days": 21}\n' > "$RN/wiki.config.json"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert_contains "nudge fires when reflect has never run" "maintenance: reflect has never run (cap 21d)" "$out"

echo "--- session-status.sh: reflect maintenance nudge (fresh reflection silences it) ---"
touch "$RN/analyses/reflection-$(date -u +%Y-%m-%d).md"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert "no nudge with a fresh reflection file" "0" "$(printf '%s' "$out" | grep -c 'maintenance: reflect')"

echo "--- session-status.sh: reflect maintenance nudge (stale reflection fires) ---"
rm -f "$RN/analyses/reflection-"*.md
touch "$RN/analyses/reflection-2020-01-01.md"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert_contains "nudge fires when the newest reflection is older than the cap" \
  "cap 21d" "$out"
assert_contains "nudge names how long ago reflect last ran" "maintenance: reflect last ran" "$out"
rm -f "$RN/analyses/reflection-"*.md

echo "--- session-status.sh: lint-history delta line ---"
: > "$RNH"
printf '2026-01-01T00:00:00Z\tbroken-links:0  orphans:0  islands:1\n' >> "$RNH"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert "no delta line with only one history entry" "0" \
  "$(printf '%s' "$out" | grep -c 'advisories since last lint')"
printf '2026-01-02T00:00:00Z\tbroken-links:0  orphans:1  islands:2\n' >> "$RNH"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert_contains "delta line lists changed counters" \
  "advisories since last lint: orphans 0->1, islands 1->2" "$out"
assert "delta line omits unchanged counters" "0" \
  "$(printf '%s' "$out" | grep -o 'advisories since last lint:[^|]*' | grep -c 'broken-links')"

echo "--- session-status.sh: a counter flipping to ? is reported as a checker failure ---"
printf '2026-01-03T00:00:00Z\tbroken-links:0  orphans:?  islands:2\n' >> "$RNH"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert_contains "numeric-to-? transition is reported, not dropped" \
  "orphans 1->? (checker failed)" "$out"

echo "--- session-status.sh: a non-integer reflect_nudge_days is ignored loudly ---"
printf '{"reflect_nudge_days": "5.5"}\n' > "$RN/wiki.config.json"
out=$(WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>&1)
assert_contains "invalid nudge value is named in a warning" \
  "reflect_nudge_days is not a whole number" "$out"
assert "invalid nudge value emits no stderr integer error" "0" \
  "$(printf '%s' "$out" | grep -c 'integer expression expected')"

echo "--- session-status: no wiki at the root yet -> a hint for the agent, nothing for the user ---"
NW="$(mktemp -d)/not-a-wiki"
out=$(printf '{}' | WIKI_ROOT="$NW" bash "$H/session-status.sh" 2>/dev/null)
msg=$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["hookSpecificOutput"]["additionalContext"]); print("user-msg:" + d.get("systemMessage",""))' 2>&1)
assert_contains "names the root it looked in" "no wiki at $NW yet" "$msg"
assert_contains "and offers setup" "wiki-setup skill" "$msg"
assert_contains "without a message to the user" "user-msg:" "$(printf '%s' "$msg" | grep -x 'user-msg:')"
mkdir -p "$NW/.claude"; printf '{}' > "$NW/.claude/settings.json"; mkdir -p "$NW/.claude/projects"
out=$(printf '{}' | WIKI_ROOT="$NW/.claude" bash "$H/session-status.sh" 2>/dev/null)
msg=$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("systemMessage",""))' 2>&1)
assert_contains "a root that is an agent config folder warns the user" "is an agent's configuration folder, not a wiki" "$msg"
assert_contains "and says nothing is saved there" "Nothing is being read or saved there" "$msg"
mkdir -p "$NW/proj"; printf 'x\n' > "$NW/proj/README.md"
msg=$(printf '{}' | WIKI_ROOT="$NW/proj" bash "$H/session-status.sh" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("systemMessage",""))' 2>&1)
assert_contains "a root with unrelated files warns the user too" "has files but is not a wiki" "$msg"
rm -rf "$(dirname "$NW")"

echo "--- session-status: always reports, whatever breaks ---"
cp "$RN/wiki.config.json" "$RN/cfg.bak" 2>/dev/null || echo '{}' > "$RN/cfg.bak"
printf '{"content_dirs": 5}\n' > "$RN/wiki.config.json"
out=$(printf '{}' | WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>/dev/null)
msg=$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["hookSpecificOutput"]["additionalContext"].split(")")[0]); print(d.get("systemMessage",""))' 2>&1)
assert_contains "a bad config still yields valid JSON naming the root" "(wiki root: $RN" "$msg"
assert_contains "and says what failed" "session-status failed part-way (TypeError" "$msg"
mv "$RN/cfg.bak" "$RN/wiki.config.json"
out=$(printf '{}' | WIKI_ROOT="$RN" WIKI_PYTHON=/nonexistent-python bash "$H/session-status.sh" 2>/dev/null)
msg=$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["systemMessage"])' 2>&1)
assert_contains "no Python still yields valid JSON saying so" "Python 3 not found or failed" "$msg"
out=$(printf '{"source":"compact","transcript_path":"\xff\xfe"}' | WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>/dev/null)
assert "a payload with invalid UTF-8 still yields valid JSON" "ok" \
  "$(printf '%s' "$out" | python3 -c 'import json,sys; json.load(sys.stdin); print("ok")' 2>&1)"
mkdir -p "$RN/status.d"; printf 'echo "dropin-ran"\n' > "$RN/status.d/a.sh"
out=$(printf '{}' | WIKI_ROOT="$RN" bash "$H/session-status.sh" 2>/dev/null)
assert_contains "a status.d drop-in runs and its output reaches the context" "dropin-ran" "$out"
rm -rf "$RN/status.d"
rm -rf "$(dirname "$RN")"

finish
