#!/usr/bin/env bash
# wiki-fm writes, session-touched, and Stop-hook attribution of a commit-gate failure.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

FW="$(mktemp -d)/wiki"
mkdir -p "$FW"/{notes,hooks}
cp -r "$H"/* "$FW/hooks/" 2>/dev/null
chmod +x "$FW"/hooks/*.sh "$FW"/hooks/*.py "$FW/hooks/pre-commit" 2>/dev/null
printf '{"auto_commit": true, "auto_push": false}\n' > "$FW/wiki.config.json"
printf -- '---\ntype: index\ntitle: K\n---\n[a](notes/alpha.md) [b](notes/beta.md)\n' > "$FW/KNOWLEDGE.md"
for n in alpha beta; do cat > "$FW/notes/$n.md" <<EOF
---
type: notes
title: $n
timestamp: 2026-01-01
status: draft
sources: [none]
---
body [k](../KNOWLEDGE.md)
EOF
done
printf '/.auto-commit-failed\n' > "$FW/.gitignore"
git -C "$FW" init -q
git -C "$FW" config user.name t; git -C "$FW" config user.email t@t
git -C "$FW" config core.hooksPath hooks
git -C "$FW" add -A && git -C "$FW" commit -qm init >/dev/null 2>&1
FM="python3 $CORE/bin/wiki-fm"

echo "--- wiki-fm: one edit, escaped, in place ---"
out=$($FM set "$FW/notes/alpha.md" 'ask=is "this" right?' status=stable 2>&1); rc=$?
assert "set exits 0" "0" "$rc"
assert_contains "a value with quotes is escaped" 'ask: "is \"this\" right?"' "$(cat "$FW/notes/alpha.md")"
assert_contains "the legacy timestamp becomes generated, moved to now" "at: \"$(date -u +%Y-%m-%d)T" \
  "$(grep '^generated:' "$FW/notes/alpha.md")"
assert "a pre-existing field keeps its place" "5" "$(grep -n '^status:' "$FW/notes/alpha.md" | cut -d: -f1)"
out=$($FM get "$FW/notes/alpha.md" ask 2>&1)
assert_contains "get reads it back, as written" 'ask: "is \"this\" right?"' "$out"
assert "with no word count (a work-tracking leftover, removed)" "0" "$(printf '%s' "$out" | grep -c '(3w)')"
$FM set "$FW/notes/alpha.md" ask= >/dev/null 2>&1

echo "--- wiki-fm: --dry-run belongs to stamp; set refuses it and writes nothing ---"
before=$(cat "$FW/notes/beta.md")
out=$($FM --dry-run set "$FW/notes/beta.md" status=ok 2>&1); rc=$?
assert "set --dry-run exits 2" "2" "$rc"
assert_contains "and says which command takes it" "--dry-run applies to stamp only" "$out"
assert "the page is untouched" "$before" "$(cat "$FW/notes/beta.md")"
assert "an empty value removes the field" "0" "$(grep -c '^ask:' "$FW/notes/alpha.md")"
out=$($FM set "$FW/notes/alpha.md" status=x --if-unset status 2>&1); rc=$?
assert "--if-unset leaves a set field alone" "3" "$rc"
git -C "$FW" add -A && git -C "$FW" commit -qm fm >/dev/null 2>&1

echo "--- session-touched: a write counts, a read does not ---"
TR="$(dirname "$FW")/writer.jsonl"; RD="$(dirname "$FW")/reader.jsonl"
python3 - "$TR" "$RD" "$FW" <<'PYEOF'
import json, sys
tr, rd, fw = sys.argv[1:4]
def use(name, inp):
    return json.dumps({"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": name, "input": inp}]}}) + "\n"
open(tr, "w").write(use("Bash", {"command": "python3 - <<'E'\nopen('notes/beta.md','w').write(x)\nE"}))
open(rd, "w").write(use("Bash", {"command": "cat notes/beta.md 2>/dev/null"}) +
                    use("Write", {"file_path": fw + "/notes/alpha.md"}))
PYEOF
assert "a Bash write is attributed" "notes/beta.md" "$(python3 "$H/session-touched.py" "$TR" "$FW" notes/beta.md)"
assert "a read with a stderr redirect is not" "" "$(python3 "$H/session-touched.py" "$RD" "$FW" notes/beta.md)"
assert "a Write tool call is attributed" "notes/alpha.md" "$(python3 "$H/session-touched.py" "$RD" "$FW" notes/alpha.md)"

echo "--- auto-commit: the writer is blocked once, a bystander commits around it ---"
printf -- '---\ntype: notes\ntitle: beta\ntimestamp: 2026-01-01\nsources: [none]\n---\nbody [gone](missing.md) [k](../KNOWLEDGE.md)\n' > "$FW/notes/beta.md"
printf 'other session finding\n' > "$FW/notes/note.txt"
head0=$(git -C "$FW" rev-parse HEAD)
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":false,"transcript_path":"%s"}' "$TR" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "the writing session gets exit 2" "2" "$rc"
assert_contains "with the failing line" "BROKEN LINK notes/beta.md -> missing.md" "$out"
assert_contains "and how to fix it" "wiki-fm set" "$out"
assert "nothing is committed on a block" "$head0" "$(git -C "$FW" rev-parse HEAD)"
assert "nothing is left staged" "" "$(git -C "$FW" diff --cached --name-only)"
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":false,"transcript_path":"%s"}' "$RD" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "a bystander exits 0" "0" "$rc"
assert "and prints nothing" "" "$out"
assert "the bystander commits the other file" "notes/note.txt" "$(git -C "$FW" show --name-only --format= HEAD | grep note.txt)"
assert "and holds the failing page back" " M notes/beta.md" "$(git -C "$FW" status --short notes/beta.md)"
assert_contains "the breadcrumb names the held page" "notes/beta.md" "$(cat "$FW/.auto-commit-failed")"
out=$(WIKI_ROOT="$FW" bash "$H/session-status.sh" </dev/null 2>/dev/null)
ctxt=$(printf '%s' "$out" | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("hookSpecificOutput",{}).get("additionalContext",""))
except Exception: print("")')
assert_contains "the next session's model is told the page is held" "notes/beta.md" "$ctxt"
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":true,"transcript_path":"%s"}' "$TR" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "the writer's second stop does not loop" "1" "$rc"
assert_contains "it reports the held page once" "held back" "$out"
printf -- '---\ntype: notes\ntitle: beta\ntimestamp: 2026-01-01\nsources: [none]\n---\nbody fixed [k](../KNOWLEDGE.md)\n' > "$FW/notes/beta.md"
printf '{"hook_event_name":"Stop"}' | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "once fixed the page commits" "0" "$rc"
assert "the tree is clean" "" "$(git -C "$FW" status --short)"
assert "the breadcrumb clears" "no" "$([ -e "$FW/.auto-commit-failed" ] && echo yes || echo no)"
rm -rf "$(dirname "$FW")"

finish
