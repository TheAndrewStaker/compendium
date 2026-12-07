#!/usr/bin/env bash
# wiki-scaffold: the template tree lints clean and its pre-commit gate blocks.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- template scaffold lints clean + pre-commit gate blocks ---"
# wiki-setup's deterministic core: templates/tree + the wiki's own hook copies must yield a
# lint-green wiki whose pre-commit rejects a broken link and passes a clean commit.
T="$(mktemp -d)/fresh"
out=$(python3 "$CORE/bin/wiki-scaffold" "$T"); rc=$?
assert "wiki-scaffold succeeds" "0" "$rc"
assert_contains "wiki-scaffold renames the gitignore" "created .gitignore" "$out"
assert "wiki-scaffold stamps KNOWLEDGE.md's generated.at to now" "1" \
  "$(grep -c "^generated: {by: \"process:compendium\", at: \"$(date -u +%Y-%m-%d)T" "$T/KNOWLEDGE.md")"
assert "a new wiki carries no legacy timestamp" "0" "$(grep -rc '^timestamp:' "$T"/*.md | grep -vc ':0$')"
echo "kept" > "$T/notes/mine.md"; cp "$T/KNOWLEDGE.md" "$T/K.before"; echo extra >> "$T/KNOWLEDGE.md"
out=$(python3 "$CORE/bin/wiki-scaffold" "$T")
assert_contains "a re-run creates nothing" "SCAFFOLD created=0" "$out"
assert "a re-run keeps an edited file" "extra" "$(tail -1 "$T/KNOWLEDGE.md")"
mv "$T/K.before" "$T/KNOWLEDGE.md"; rm "$T/notes/mine.md"
git -C "$T" init -q
git -C "$T" config core.hooksPath hooks
git -C "$T" add -A
git -C "$T" -c user.name=t -c user.email=t@t commit -qm scaffold >/dev/null 2>&1; rc=$?
assert "fresh scaffold commits through the gate" "0" "$rc"
bash "$T/hooks/lint.sh" "$T" >/dev/null 2>&1; rc=$?
assert "fresh scaffold lints clean" "0" "$rc"
printf -- '---\ntype: notes\ntitle: bad\n---\n[broken](../nope/missing.md)\n' > "$T/notes/bad.md"
git -C "$T" add -A
git -C "$T" -c user.name=t -c user.email=t@t commit -qm bad >/dev/null 2>&1; rc=$?
assert "pre-commit blocks a broken-link commit" "yes" "$([ "$rc" -ne 0 ] && echo yes || echo no)"
git -C "$T" reset -q; rm "$T/notes/bad.md"
printf -- '---\ntype: concept\ntitle: Lonely\nstale_after: 2099-01-01\n---\n\nNothing links here.\n' > "$T/concepts/lonely.md"
git -C "$T" add -A
out=$(git -C "$T" -c user.name=t -c user.email=t@t commit -qm orphan 2>&1); rc=$?
assert "a fresh wiki refuses an orphan page" "yes" "$([ "$rc" -ne 0 ] && echo yes || echo no)"
assert_contains "and names it" "concepts/lonely.md" "$out"
printf -- '- [Lonely](lonely.md)\n' >> "$T/concepts/index.md"
git -C "$T" add -A
out=$(git -C "$T" -c user.name=t -c user.email=t@t commit -qm indexed 2>&1); rc=$?
assert "linking it from its index lets it commit" "0" "$rc"
rm -rf "$(dirname "$T")"

finish
