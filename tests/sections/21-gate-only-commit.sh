#!/usr/bin/env bash
# lint gate-only mode, wiki-commit's private index.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- lint gate-only mode: the commit verdict without the advisory sweep ---"
GW="$(mktemp -d)/wiki"
mkdir -p "$GW/entities"
printf -- '---\ntype: entity\ntitle: A\ndescription: d\nstale_after: 2099-01-01\n---\nsee [b](b.md)\n' > "$GW/entities/a.md"
printf -- '---\ntype: entity\ntitle: B\ndescription: d\nstale_after: 2099-01-01\n---\nsee [a](a.md)\n' > "$GW/entities/b.md"
git -C "$GW" init -q && git -C "$GW" add -A
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$GW" 2>&1); rc=$?
assert "a clean wiki passes gate-only" "0" "$rc"
assert "and prints only the verdict" "1" "$(printf '%s\n' "$out" | grep -c .)"
assert "gate-only writes no history line" "no" "$([ -e "$GW/.compendium/lint-history.tsv" ] && echo yes || echo no)"
printf -- '---\ntype: entity\ntitle: A\ndescription: d\nstale_after: 2099-01-01\n---\nsee [gone](gone.md)\n' > "$GW/entities/a.md"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$GW" 2>&1); rc=$?
assert "a broken link still fails gate-only" "1" "$rc"
assert_contains "and names the link" "BROKEN" "$out"
printf -- '---\ntype: entity\ntitle: Alpha Widget\ndescription: d\nstale_after: 2099-01-01\n---\nsee [b](b.md)\n' > "$GW/entities/a.md"
printf -- '---\ntype: entity\ntitle: B\ndescription: d\nstale_after: 2099-01-01\n---\nThe Alpha Widget, unlinked. [c](c.md)\n' > "$GW/entities/b.md"
printf -- '---\ntype: entity\ntitle: C\ndescription: d\nstale_after: 2099-01-01\n---\n[a](a.md)\n' > "$GW/entities/c.md"
printf -- '---\ntype: entity\ntitle: D\ndescription: d\nstale_after: 2099-01-01\n---\nnothing links here. [a](a.md)\n' > "$GW/entities/d.md"
git -C "$GW" add -A
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$GW" 2>&1); rc=$?
assert "an error rule refuses in gate-only (no limit needed)" "1" "$rc"
assert_contains "and reports the rule" "ERROR orphans=" "$out"
assert_contains "and names the orphan page" "ORPHAN entities/d.md" "$out"
rm -rf "$(dirname "$GW")"

echo "--- wiki-commit: a private index, so sessions never commit each other's staging ---"
CW="$(mktemp -d)/wiki"
mkdir -p "$CW/hooks"
cp -r "$H"/* "$CW/hooks/" 2>/dev/null
chmod +x "$CW"/hooks/*.sh "$CW"/hooks/*.py "$CW/hooks/pre-commit" 2>/dev/null
printf '{"agent_commit_guard": true, "agent_env_vars": ["WIKI_TEST_AGENT"]}\n' > "$CW/wiki.config.json"
printf -- '---\ntype: entity\ntitle: Mine\ndescription: d\nstale_after: 2099-01-01\n---\nx\n' > "$CW/mine.md"
printf -- '---\ntype: entity\ntitle: Theirs\ndescription: d\nstale_after: 2099-01-01\n---\nx\n' > "$CW/theirs.md"
printf -- '---\ntype: index\ntitle: K\n---\n[m](mine.md) [t](theirs.md)\n' > "$CW/KNOWLEDGE.md"
git -C "$CW" init -q
git -C "$CW" config user.name t; git -C "$CW" config user.email t@t
git -C "$CW" config core.hooksPath hooks
git -C "$CW" add -A && git -C "$CW" commit -qm init >/dev/null 2>&1
WC="python3 $CORE/bin/wiki-commit --root $CW"
printf 'mine edited\n' >> "$CW/mine.md"
printf 'theirs edited\n' >> "$CW/theirs.md"
git -C "$CW" add theirs.md
out=$($WC -m "mine only" mine.md 2>&1); rc=$?
assert "wiki-commit succeeds" "0" "$rc"
assert "it commits only the named path" "mine.md" "$(git -C "$CW" show --name-only --format= HEAD | grep -v STATE.md)"
assert "another session's staging is untouched" "M  theirs.md" "$(git -C "$CW" status --short theirs.md)"
assert "the committed path is not left staged in reverse" "" "$(git -C "$CW" status --short mine.md)"
out=$($WC -m "again" mine.md 2>&1); rc=$?
assert "a clean path is a no-op, not a failure" "0:nothing to commit" "$rc:$out"
out=$(WIKI_TEST_AGENT=1 git -C "$CW" commit -qm "bare" 2>&1); rc=$?
assert "the guard refuses a bare commit from an agent shell" "1" "$rc"
assert_contains "and names the tool" "wiki-commit -m" "$out"
out=$(git -C "$CW" commit -qm "human" 2>&1); rc=$?
assert "a commit outside an agent shell is allowed" "0" "$rc"
printf 'more\n' >> "$CW/mine.md"
out=$(WIKI_TEST_AGENT=1 $WC -m "agent via tool" --all 2>&1); rc=$?
assert "wiki-commit passes the guard from an agent shell" "0" "$rc"
rm -rf "$(dirname "$CW")"

echo "--- wiki-commit and lint say refused (the gate) or error (could not run) ---"
SG="$(mktemp -d)/w"; python3 "$CORE/bin/wiki-scaffold" "$SG" >/dev/null
git -C "$SG" init -q; git -C "$SG" config core.hooksPath hooks; git -C "$SG" config user.name t; git -C "$SG" config user.email t@t
git -C "$SG" add -A; git -C "$SG" -c commit.gpgsign=false commit -qm i --no-verify
printf -- '---\ntype: concept\ntitle: Bad\n---\n[x](nowhere.md)\n' > "$SG/concepts/bad.md"
out=$(python3 "$CORE/bin/wiki-commit" --root "$SG" -m t concepts/bad.md 2>&1); rc=$?
assert "a gate failure is refused (exit 1)" "1" "$rc"
assert_contains "and says refused" "wiki-commit: refused" "$out"
assert_contains "with lint's own verdict line" "lint: refused, the wiki fails its gate" "$out"
rm "$SG/concepts/bad.md"
git -C "$SG" config commit.gpgsign true; git -C "$SG" config gpg.program false
printf 'one more line\n' >> "$SG/ROADMAP.md"
out=$(python3 "$CORE/bin/wiki-commit" --root "$SG" -m t ROADMAP.md 2>&1)
assert_contains "a failure after the gate passed is reported as an error" "wiki-commit: error" "$out"
assert "and not as a refusal" "0" "$(printf '%s' "$out" | grep -c 'wiki-commit: refused')"
rm -rf "$(dirname "$SG")"

finish
