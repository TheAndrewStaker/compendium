#!/usr/bin/env bash
# missed_links_added per-commit gate, and the commit gate reading the index.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- missed_links_added: a commit that newly names a page unlinked is refused; bystanders pass ---"
DW="$(mktemp -d)/wiki"
mkdir -p "$DW"/{entities,notes,hooks}
cp -r "$H"/* "$DW/hooks/" 2>/dev/null
chmod +x "$DW"/hooks/*.sh "$DW"/hooks/*.py "$DW/hooks/pre-commit" 2>/dev/null
printf '{"auto_commit": true}\n' > "$DW/wiki.config.json"
printf -- '---\ntype: index\ntitle: K\n---\n[alpha](entities/alpha.md) [note](notes/n.md)\n' > "$DW/KNOWLEDGE.md"
printf -- '---\ntype: entity\ntitle: Alpha Widget\ndescription: d\nstale_after: 2099-01-01\n---\nx [k](../KNOWLEDGE.md)\n' > "$DW/entities/alpha.md"
printf -- '---\ntype: notes\ntitle: N\ndescription: d\nstale_after: 2099-01-01\nsources: [none]\n---\nnothing yet [k](../KNOWLEDGE.md)\n' > "$DW/notes/n.md"
printf '/.auto-commit-failed\n' > "$DW/.gitignore"
git -C "$DW" init -q; git -C "$DW" config user.name t; git -C "$DW" config user.email t@t
git -C "$DW" config core.hooksPath hooks
git -C "$DW" add -A && git -C "$DW" commit -qm init >/dev/null 2>&1
printf -- '---\ntype: notes\ntitle: N\ndescription: d\nstale_after: 2099-01-01\nsources: [none]\n---\nThe Alpha Widget is here [k](../KNOWLEDGE.md)\n' > "$DW/notes/n.md"
out=$(python3 "$H/missed-links.py" --delta "$DW")
assert_contains "delta names the page and the term" "MISSED-LINK-ADDED notes/n.md (1: Alpha Widget)" "$out"
assert_contains "and counts pages" "MISSED_LINKS_ADDED=1" "$out"
git -C "$DW" add -A
out=$(WIKI_CHECK_INDEX=1 WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$DW" 2>&1); rc=$?
assert "the gate refuses the commit" "1" "$rc"
assert_contains "and names the page in gate-only output" "MISSED-LINK-ADDED notes/n.md" "$out"
git -C "$DW" reset -q
TRW="$(dirname "$DW")/w.jsonl"
python3 - "$TRW" "$DW" <<'PYEOF'
import json, sys
tr, dw = sys.argv[1:3]
open(tr, "w").write(json.dumps({"type": "assistant", "message": {"content": [
    {"type": "tool_use", "name": "Write", "input": {"file_path": dw + "/notes/n.md"}}]}}) + "\n")
PYEOF
printf 'other\n' > "$DW/other.txt"
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":false,"transcript_path":"%s"}' "$TRW" | WIKI_ROOT="$DW" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "the writer is blocked once" "2" "$rc"
assert_contains "with the missed link named" "MISSED-LINK-ADDED notes/n.md" "$out"
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":false}' | WIKI_ROOT="$DW" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "a bystander commits around it" "0" "$rc"
assert "committing its own file" "other.txt" "$(git -C "$DW" show --name-only --format= HEAD | grep other)"
assert "and holding the unlinked page back" " M notes/n.md" "$(git -C "$DW" status --short notes/n.md)"
printf -- '---\ntype: notes\ntitle: N\ndescription: d\nstale_after: 2099-01-01\nsources: [none]\n---\nThe [Alpha Widget](../entities/alpha.md) is here [k](../KNOWLEDGE.md)\n' > "$DW/notes/n.md"
printf '{"hook_event_name":"Stop","stop_hook_active":false,"transcript_path":"%s"}' "$TRW" | WIKI_ROOT="$DW" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "linked, the page commits" "0" "$rc"
assert "and the tree is clean" "" "$(git -C "$DW" status --short)"
printf -- '---\ntype: notes\ntitle: Old\ndescription: d\nstale_after: 2099-01-01\nsources: [none]\n---\nThe Alpha Widget again [k](../KNOWLEDGE.md)\n' > "$DW/notes/old.md"
git -C "$DW" add -A && git -C "$DW" -c core.hooksPath=/dev/null commit -qm old >/dev/null 2>&1
git -C "$DW" mv notes/old.md notes/renamed.md
assert_contains "a staged rename keeps its old mentions" "MISSED_LINKS_ADDED=0" "$(WIKI_CHECK_INDEX=1 python3 "$H/missed-links.py" --delta "$DW")"
rm -rf "$(dirname "$DW")"

echo "--- commit gate reads the index: another session's dirty page cannot fail this commit ---"
IX="$(mktemp -d)/wiki"
mkdir -p "$IX"/{notes,initiatives,hooks}
cp -r "$H"/* "$IX/hooks/" 2>/dev/null
chmod +x "$IX"/hooks/*.sh "$IX"/hooks/*.py "$IX/hooks/pre-commit" 2>/dev/null
printf '{"auto_commit": true}\n' > "$IX/wiki.config.json"
printf -- '---\ntype: index\ntitle: K\n---\n[x](notes/x.md) [b](initiatives/b.md)\n' > "$IX/KNOWLEDGE.md"
printf -- '---\ntype: concept\ntitle: X\ndescription: d\nstale_after: 2099-01-01\n---\nlinks [k](../KNOWLEDGE.md)\n' > "$IX/notes/x.md"
printf -- '---\ntype: initiative\ntitle: B\ntimestamp: 2026-01-01\ndescription: d\nstale_after: 2099-01-01\n---\nbody [k](../KNOWLEDGE.md)\n' > "$IX/initiatives/b.md"
printf '/.auto-commit-failed\n' > "$IX/.gitignore"
git -C "$IX" init -q; git -C "$IX" config user.name t; git -C "$IX" config user.email t@t
git -C "$IX" config core.hooksPath hooks
git -C "$IX" add -A && git -C "$IX" commit -qm init >/dev/null 2>&1
printf -- '---\ntype: entity\ntitle: X\n---\nnow an entity with no description [k](../KNOWLEDGE.md)\n' > "$IX/notes/x.md"
bash "$H/lint.sh" "$IX" >/dev/null 2>&1; rc=$?
assert "the working tree fails the missing-fields rule" "1" "$rc"
WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$IX" >/dev/null 2>&1; rc=$?
assert "the index, still at HEAD, passes the same rule" "0" "$rc"
printf 'more\n' >> "$IX/initiatives/b.md"
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":false}' | WIKI_ROOT="$IX" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "a bystander's stop commits" "0" "$rc"
assert "with its own page" "initiatives/b.md" "$(git -C "$IX" show --name-only --format= HEAD | grep b.md)"
assert "and holds the other session's failing page back" " M notes/x.md" "$(git -C "$IX" status --short notes/x.md)"
assert_contains "the breadcrumb names the held page, not a failed commit" "held back" "$(cat "$IX/.auto-commit-failed")"
rm -rf "$(dirname "$IX")"

finish
