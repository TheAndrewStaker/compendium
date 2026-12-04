#!/usr/bin/env bash
# The wrap skill's dogfood fixes (home wiki, 2026-12-04). A skeptical review of a real wrap found it
# filed facts but missed what mattered: unreleased work stranded again was filed as new, not as a
# recurrence of the decision that was meant to prevent it; STATE's focus block kept done "owner next"
# lines; the session was wrapped from a compaction summary, not the user's turns; facts were copied
# into agent memory too; adding a source left the page due at once. The skill is prose, so these are
# pins on its text, plus the one deterministic piece it relies on: user-turns.py ships in the wiki.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

S=$(cat "$CORE/skills/wrap/SKILL.md")
assert_contains "work from the user's turns after a compaction" "user-turns.py" "$S"
assert_contains "a failure is checked for a repeat" "A failure may be a repeat" "$S"
assert_contains "a recurrence is a dated section, never a rewrite" 'dated "Recurred" section' "$S"
assert_contains "STATE entries the session touched are brought current" "bring every entry this session touched up to date" "$S"
assert_contains "a checked new source records verified" "record \`verified=now\` in the same step" "$S"
assert_contains "agent memory keeps a pointer, not a copy" "One home per fact includes agent memory" "$S"
assert_contains "a skipped step is reported" "any
   step you skipped" "$S"

echo "--- user-turns.py is vendored into a wiki, so the command in the skill runs there ---"
TW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$TW" --owner Tester >/dev/null
assert "hooks/user-turns.py is in the wiki" "1" "$([ -f "$TW/hooks/user-turns.py" ] && echo 1 || echo 0)"
TR="$(dirname "$TW")/t.jsonl"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"ship it on Monday"},"timestamp":"2026-12-04T20:00:00Z"}' \
  '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"x"}]}}' > "$TR"
out=$(python3 "$TW/hooks/user-turns.py" "$TR")
assert_contains "it lists a user turn" "ship it on Monday" "$out"
assert "and skips tool results" "0" "$(printf '%s' "$out" | grep -c tool_result)"
rm -rf "$(dirname "$TW")"

finish
