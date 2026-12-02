#!/usr/bin/env bash
# worktrack setup (--stage / --finish), status, payload protection; core wiki-vendor's cleanup
# of files the previous install delivered (VENDOR-ORPHAN for edited ones); LEGACY evidence (a
# wiki scaffolded from the old template is NOT flagged; real usage is).
# Sourced setup (tests/lib.sh) gives CORE, H, WT, X, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"
WTC() { python3 "$WT/bin/worktrack" "$@" 2>&1; }

new_wiki() { # new_wiki <dir>: a scaffolded, vendored, committed core-only wiki
  python3 "$CORE/bin/wiki-scaffold" "$1" >/dev/null 2>&1
  git -C "$1" init -q; git -C "$1" config user.name t; git -C "$1" config user.email t@t
  git -C "$1" config core.hooksPath hooks
  git -C "$1" add -A; git -C "$1" commit -qm init >/dev/null 2>&1
}

echo "--- stage, idempotence, finish, status ---"
SW="$(mktemp -d)/wiki"; new_wiki "$SW"
assert "a fresh core-only wiki commits cleanly" "" "$(git -C "$SW" status --porcelain)"
assert "and is not flagged as missing work tracking" "" "$(python3 "$H/ext.py" legacy "$SW")"
out=$(WTC status --root "$SW"); rc=$?
assert "status before setup: not installed" "1" "$rc"
WTC setup --stage --root "$SW" >/dev/null
snap() { (cd "$SW" && cat wiki.config.json AGENTS.md STATE.md .gitignore 2>/dev/null | python3 -c 'import hashlib,sys; print(hashlib.sha1(sys.stdin.buffer.read()).hexdigest())'); }
s1=$(snap); WTC setup --stage --root "$SW" >/dev/null; s2=$(snap)
assert "stage is idempotent" "$s1" "$s2"
assert "the extension is registered" "ok" "$(python3 "$H/ext.py" list "$SW" | awk -F'\t' '$1=="worktrack"{print $4}')"
assert "initiatives/ is a content dir" "yes" "$(grep -q '"initiatives/"' "$SW/wiki.config.json" && echo yes || echo no)"
assert "core's own content dirs are kept" "yes" "$(grep -q '"entities/"' "$SW/wiki.config.json" && echo yes || echo no)"
assert "one marked section in AGENTS.md" "1" "$(grep -c 'worktrack:begin' "$SW/AGENTS.md")"
assert "the board block in STATE.md" "1" "$(grep -c 'board:begin' "$SW/STATE.md")"
out=$(WTC setup --finish --root "$SW"); rc=$?
assert "finish commits" "0" "$rc"
assert "the tree is clean after finish" "" "$(git -C "$SW" status --porcelain)"
assert "lint is green after setup" "0" "$(bash "$SW/hooks/lint.sh" "$SW" >/dev/null 2>&1; echo $?)"
assert "status: current" "WORKTRACK current" "$(WTC status --root "$SW" | tail -1)"
printf '# local edit\n' >> "$SW/.wiki/ext/worktrack/board.py"
assert "status names a payload edited in the wiki" "WORKTRACK ahead" "$(WTC status --root "$SW" | tail -1)"
assert_contains "vendor-check reports it" "EXT-MODIFIED .wiki/ext/worktrack/board.py" "$(python3 "$SW/hooks/vendor-check.py" "$SW")"
out=$(WTC setup --stage --root "$SW")
assert_contains "re-staging keeps the edit and says so" "EXT-ORPHAN .wiki/ext/worktrack/board.py" "$out"
assert "the edit survived" "1" "$(grep -c '# local edit' "$SW/.wiki/ext/worktrack/board.py")"
printf 'mine\n' > "$SW/.wiki/ext/worktrack/my-helper.py"
out=$(WTC setup --stage --root "$SW")
assert "a file the user added to the payload dir survives setup" "yes" \
  "$([ -f "$SW/.wiki/ext/worktrack/my-helper.py" ] && echo yes || echo no)"
assert_contains "and is reported" "EXT-ORPHAN .wiki/ext/worktrack/my-helper.py" "$out"

echo "--- finish refuses before the core refresh; stage reads core defaults from the installed core ---"
# A wiki whose engine predates the defaults (vendored before VENDOR.manifest, or none at all):
# stage reads them from the core plugin being installed, so the list is complete, not guessed.
NW="$(mktemp -d)/wiki"; mkdir -p "$NW"; printf -- '---\ntype: index\ntitle: K\n---\n' > "$NW/KNOWLEDGE.md"
out=$(WTC setup --stage --root "$NW"); rc=$?
assert "stage succeeds from the installed core's defaults" "0" "$rc"
assert_contains "and keeps core's folders in content_dirs" '"concepts/"' "$(cat "$NW/wiki.config.json")"
assert_contains "plus the add-on's" '"initiatives/"' "$(cat "$NW/wiki.config.json")"
# With no core anywhere (an add-on copy with no core beside it, nothing in WIKI_CORE_LIB) it
# still refuses rather than write a partial list.
LONE="$(mktemp -d)/addon"; cp -r "$WT" "$LONE"
NW2="$(mktemp -d)/wiki"; mkdir -p "$NW2"; printf -- '---\ntype: index\ntitle: K\n---\n' > "$NW2/KNOWLEDGE.md"
out=$(WIKI_CORE_LIB= python3 "$LONE/bin/worktrack" setup --stage --root "$NW2" 2>&1); rc=$?
assert "with no core to read, stage refuses" "1" "$rc"
assert "and writes no content_dirs" "no" "$(grep -q content_dirs "$NW2/wiki.config.json" 2>/dev/null && echo yes || echo no)"
rm -rf "$(dirname "$LONE")" "$(dirname "$NW2")"
out=$(WTC setup --finish --root "$NW"); rc=$?
assert "finish refuses while the core engine is not refreshed" "1" "$rc"
assert_contains "and says what to run" "wiki-vendor --install" "$out"

echo "--- an allowlist .gitignore gets !/.wiki/ ---"
AW="$(mktemp -d)/wiki"; new_wiki "$AW"
printf '/*\n!/.gitignore\n!/*.md\n!/wiki.config.json\n!/hooks/\n!/bin/\n!/entities/\n' > "$AW/.gitignore"
WTC setup --stage --root "$AW" >/dev/null
assert "the payload is not ignored after stage" "1" \
  "$(git -C "$AW" check-ignore -q --no-index .wiki/ext/worktrack/ext.json; echo $?)"

echo "--- core vendor cleanup ---"
VW="$(mktemp -d)/wiki"; new_wiki "$VW"
printf 'old\n' > "$VW/hooks/retired.py"; printf 'old\n' > "$VW/hooks/edited.py"
h=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(b"old\n").hexdigest())')
printf '%s  hooks/retired.py\n%s  hooks/edited.py\n%s  ../outside.txt\n%s  hooks/../../outside.txt\n' "$h" "$h" "$h" "$h" >> "$VW/hooks/VENDOR.manifest"
printf 'old\n' > "$(dirname "$VW")/outside.txt"
printf 'mine\n' > "$VW/hooks/edited.py"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$VW" 2>&1)
assert "a retired, unedited engine file is removed" "no" "$([ -f "$VW/hooks/retired.py" ] && echo yes || echo no)"
assert "an edited one is kept" "yes" "$([ -f "$VW/hooks/edited.py" ] && echo yes || echo no)"
assert_contains "and reported" "VENDOR-ORPHAN hooks/edited.py" "$out"
assert "a manifest entry outside hooks/ and bin/ is never touched" "yes" \
  "$([ -f "$(dirname "$VW")/outside.txt" ] && echo yes || echo no)"

echo "--- LEGACY evidence ---"
LW="$(mktemp -d)/wiki"; new_wiki "$LW"
mkdir -p "$LW/initiatives" "$LW/open-asks"
printf -- '---\ntype: index\n---\n- [x](x.md)\n' > "$LW/open-asks/index.md"
printf -- '---\ntype: index\ntitle: type: initiative\n---\n' > "$LW/initiatives/index.md"
assert "index pages alone are not evidence" "" "$(python3 "$H/ext.py" legacy "$LW")"
mkdir -p "$LW/journal"; printf 'Dear diary, a plain journal.\n' > "$LW/journal/2026-01-01.md"
assert "a personal journal is not evidence" "" "$(python3 "$H/ext.py" legacy "$LW")"
mkdir -p "$LW/initiatives/sub"; printf -- '---\ntype: initiative\ntitle: N\n---\n' > "$LW/initiatives/sub/n.md"
assert_contains "a nested initiative page is" "worktrack is not running" "$(python3 "$H/ext.py" legacy "$LW")"
rm -r "$LW/initiatives/sub"
printf -- '- 09:30 · alpha · shipped it\n' > "$LW/journal/2026-01-02.md"
assert_contains "a journal line in the add-on's format is" "worktrack is not running" "$(python3 "$H/ext.py" legacy "$LW")"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$LW" 2>&1); rc=$?
assert "core re-vendor refuses then" "3" "$rc"
assert_contains "naming the fix" "worktrack-setup" "$out"
assert_contains "the old engine's gate codes are recognised meanwhile" "INIT-FAIL" "$(python3 "$H/ext.py" gate-codes "$LW")"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$LW" --force-core-only 2>&1); rc=$?
assert "--force-core-only overrides" "0" "$rc"
assert_contains "and records the choice" "extensions_declined" "$(cat "$LW/wiki.config.json")"
assert "the warning stops once declined" "" "$(python3 "$H/ext.py" legacy "$LW")"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$LW" 2>&1); rc=$?
assert "and later refreshes need no flag" "0" "$rc"

finish
