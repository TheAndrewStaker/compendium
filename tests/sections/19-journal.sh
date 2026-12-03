#!/usr/bin/env bash
# journal-append.sh (creation, refusals, 20 concurrent writers) and journal/ lint exemptions.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- journal-append.sh: creates the day's file with frontmatter, appends lines ---"
JW="$(mktemp -d)/wiki"; mkdir -p "$JW"
"$X/journal-append.sh" "$JW" "09:00 · demo · first entry"
"$X/journal-append.sh" "$JW" "09:05 · demo · second entry"
today="$(date +%Y-%m-%d)"
assert "exactly one journal file for today" "1" "$(ls "$JW/journal/$today.md" 2>/dev/null | wc -l | tr -d ' ')"
assert_contains "it carries type: journal frontmatter" "type: journal" "$(cat "$JW/journal/$today.md")"
assert "both lines landed" "2" "$(grep -c '^- ' "$JW/journal/$today.md")"
assert_contains "journal index links today's page" "]($today.md)" "$(cat "$JW/journal/index.md")"
printf -- '---\ntype: journal\n---\n\n- old\n' > "$JW/journal/2001-01-01.md"; rm "$JW/journal/index.md"
"$X/journal-append.sh" "$JW" "09:10 · demo · third entry"
assert "a missing journal index is rebuilt, newest day first" "- [$today]($today.md)|- [2001-01-01](2001-01-01.md)" "$(grep '^- ' "$JW/journal/index.md" | paste -sd'|' -)"

echo "--- journal-append.sh: refuses a relative or missing wiki root ---"
RW="$(mktemp -d)"
( cd "$RW" && "$X/journal-append.sh" "slug" "09:00 · demo · misplaced" >/dev/null 2>&1 ); rel_rc=$?
assert "a relative root is refused" "yes" "$([ "$rel_rc" -ne 0 ] && echo yes || echo no)"
assert "no stray journal is created" "0" "$([ -d "$RW/slug" ] && echo 1 || echo 0)"
"$X/journal-append.sh" "$RW/missing" "09:00 · demo · misplaced" >/dev/null 2>&1; miss_rc=$?
assert "a missing root is refused" "yes" "$([ "$miss_rc" -ne 0 ] && echo yes || echo no)"
rm -rf "$RW"

echo "--- journal-append.sh: 20 concurrent writers, no line lost, lock released ---"
CW="$(mktemp -d)/wiki"; mkdir -p "$CW"; git -C "$CW" init -q
CGD="$(git -C "$CW" rev-parse --absolute-git-dir)"
mkdir "$CGD/journal-append.lock"; printf '999999\n' > "$CGD/journal-append.lock/pid"   # a dead owner's lock
for i in $(seq 1 20); do
  "$X/journal-append.sh" "$CW" "12:00 · concurrent · line $i" &
done
wait
assert "all 20 concurrent appends landed" "20" "$(grep -c '^- ' "$CW/journal/$today.md" 2>/dev/null)"
assert "the lock lives in the git dir and is cleaned up, a dead owner's included" "0" "$([ -d "$CGD/journal-append.lock" ] && echo 1 || echo 0)"
assert "so the wiki never shows it as untracked" "" "$(git -C "$CW" status --porcelain --untracked-files=all | grep -v "journal/$today.md\|journal/index.md")"
rm -rf "$(dirname "$JW")" "$(dirname "$CW")"

echo "--- lint-core.py: journal/ is exempt from STALE and ORPHAN, other dirs are not ---"
EW="$(mktemp -d)/wiki"; mkdir -p "$EW/journal" "$EW/notes"
printf '{"stale_days": 5, "orphan_exempt_dirs": ["journal/"], "stale_exempt_dirs": ["journal/"]}\n' \
  > "$EW/wiki.config.json"
cat > "$EW/journal/2020-01-01.md" <<'EOF'
---
type: journal
timestamp: 2020-01-01
---
- old
EOF
cat > "$EW/notes/old.md" <<'EOF'
---
type: notes
timestamp: 2020-01-01
synthesized_from: x
---
old, unlinked
EOF
git -C "$EW" init -q 2>/dev/null; git -C "$EW" add -A >/dev/null 2>&1
out=$(python3 "$H/lint-core.py" "$EW")
assert "journal/ file is not flagged STALE" "0" "$(printf '%s' "$out" | grep -c 'STALE journal/')"
assert "journal/ file is not flagged ORPHAN" "0" "$(printf '%s' "$out" | grep -c 'ORPHAN journal/')"
assert_contains "a non-exempt dir with the same age is still flagged STALE" "STALE notes/old.md" "$out"
assert_contains "a non-exempt dir is still flagged ORPHAN" "ORPHAN notes/old.md" "$out"
rm -rf "$(dirname "$EW")"

finish
