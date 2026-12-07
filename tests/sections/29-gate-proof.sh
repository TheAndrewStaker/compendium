#!/usr/bin/env bash
# gate-proof and gate-log.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- gate proof, gate log ---"
GW="$(mktemp -d)/wiki"; mkdir -p "$GW"/notes
printf -- '{"content_dirs": ["notes/"]}\n' > "$GW/wiki.config.json"
printf -- '---\ntype: index\ntitle: Map\n---\n[notes](notes/index.md) [state](STATE.md)\n' > "$GW/KNOWLEDGE.md"
printf -- '---\ntype: state\n---\nFocus.\n' > "$GW/STATE.md"
printf -- '- [A](a.md): first\n' > "$GW/notes/index.md"
printf -- '---\ntype: analysis\ntitle: A\ndescription: d\n---\nbody, see [catalog](index.md)\n' > "$GW/notes/a.md"
python3 "$CORE/bin/wiki-vendor" --install "$GW" >/dev/null 2>&1
git -C "$GW" init -q && git -C "$GW" config user.email t@example.com && git -C "$GW" config user.name T
git -C "$GW" add -A >/dev/null 2>&1 && git -C "$GW" commit -qm base --no-verify
gw_head=$(git -C "$GW" rev-parse HEAD)
# Not `env -u`: an MSYS `env` cannot exec some Windows Python launchers (exit 127).
nocc() { (unset CLAUDECODE; "$@"); }
gp=$(nocc python3 "$CORE/bin/wiki" --root "$GW" gate-proof 2>&1); rc=$?
assert "gate-proof fails on a wiki with no gate wired" "1" "$rc"
assert_contains "and says so" "no pre-commit gate is wired" "$gp"
git -C "$GW" config core.hooksPath hooks
gp=$(nocc python3 "$CORE/bin/wiki" --root "$GW" gate-proof 2>&1); rc=$?
assert "gate-proof passes on a wired wiki" "0" "$rc"
assert_contains "it proves both refusals" "PROVEN (broken link, unlinked page)" "$gp"
assert_contains "and reads them back from the gate log" "2 refusals and 1 commit recorded" "$gp"
assert "gate-proof leaves the wiki's HEAD alone" "$gw_head" "$(git -C "$GW" rev-parse HEAD)"
assert "and its working tree clean" "" "$(git -C "$GW" status --porcelain)"

printf -- '---\ntype: analysis\ntitle: B\ndescription: d\nstale_after: 2099-01-01\n---\n[gone](missing.md) [catalog](index.md)\n' > "$GW/notes/b.md"
printf -- '- [B](b.md): second\n' >> "$GW/notes/index.md"
nocc python3 "$CORE/bin/wiki-commit" --root "$GW" -m "bad" notes/b.md notes/index.md >/dev/null 2>&1
assert "a broken link is refused" "1" "$?"
printf -- '---\ntype: analysis\ntitle: B\ndescription: d\nstale_after: 2099-01-01\n---\n[catalog](index.md)\n' > "$GW/notes/b.md"
nocc python3 "$CORE/bin/wiki-commit" --root "$GW" -m "good" notes/b.md notes/index.md >/dev/null 2>&1
assert "the repaired page commits" "0" "$?"
gl=$(python3 "$CORE/bin/wiki" --root "$GW" gate-log 2>&1)
assert_contains "gate-log counts one refusal and one commit" "Attempts: 2  committed: 1  refused: 1" "$gl"
assert_contains "gate-log names the failed check" "broken" "$gl"

rm -rf "$(dirname "$GW")"

finish
