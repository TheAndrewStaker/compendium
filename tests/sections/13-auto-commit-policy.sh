#!/usr/bin/env bash
# auto-commit policy, lifecycle lock, breadcrumbs, and the machine-local lint history.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

# Every error rule refuses, so the fixtures here are typed pages (NO-TYPE has no skip list) and
# list their deliberate backlog (an orphan, no review date) through lint_skip.
# page_text <body>: a typed page. cfg_set <dir> <json>: merge keys into wiki.config.json.
page_text() { printf -- '---\ntype: concept\ntitle: Page\n---\n%s\n' "$1"; }
cfg_set() {
  python3 - "$1" "$2" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "wiki.config.json")
try:
    c = json.load(open(p))
except FileNotFoundError:
    c = {}
c.update(json.loads(sys.argv[2]))
json.dump(c, open(p, "w"), indent=2)
PY
}
# baseline_commit <dir>: list the tracked backlog in lint_skip and commit the config.
baseline_commit() {
  git -C "$1" add -A
  python3 "$H/lint.py" --baseline "$1" >/dev/null
  git -C "$1" add -A
  git -C "$1" commit -qm baseline
}

echo "--- auto-commit policy and lifecycle lock ---"
AUTO_TMP="$(mktemp -d)"
git -C "$AUTO_TMP" init -q
git -C "$AUTO_TMP" config user.name test
git -C "$AUTO_TMP" config user.email test@example.invalid
page_text initial > "$AUTO_TMP/page.md"
git -C "$AUTO_TMP" add page.md
git -C "$AUTO_TMP" commit -qm initial
cfg_set "$AUTO_TMP" '{"auto_commit": false, "auto_push": false}'
baseline_commit "$AUTO_TMP"
printf 'changed\n' >> "$AUTO_TMP/page.md"
before=$(git -C "$AUTO_TMP" rev-parse HEAD)
printf '{}\n' | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "disabled auto-commit is a clean no-op" "0" "$rc"
assert "disabled auto-commit creates no commit" "$before" "$(git -C "$AUTO_TMP" rev-parse HEAD)"
cfg_set "$AUTO_TMP" '{"auto_commit": true, "auto_push": false}'
mkdir "$AUTO_TMP/.git/wiki-auto-commit.lock"
printf '%s\n' "$$" > "$AUTO_TMP/.git/wiki-auto-commit.lock/pid"
printf '{}\n' | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "live lifecycle lock makes concurrent hook a no-op" "0" "$rc"
assert "lifecycle lock prevents concurrent commit" "$before" "$(git -C "$AUTO_TMP" rev-parse HEAD)"
rm "$AUTO_TMP/.git/wiki-auto-commit.lock/pid"
rmdir "$AUTO_TMP/.git/wiki-auto-commit.lock"
printf '{}\n' | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "enabled auto-commit succeeds" "0" "$rc"
assert "enabled auto-commit records changes" "yes" "$([ "$(git -C "$AUTO_TMP" rev-parse HEAD)" != "$before" ] && echo yes || echo no)"
printf 'stale failure\n' > "$AUTO_TMP/.auto-commit-failed"
printf '{}\n' | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1
assert "clean tree clears a resolved-by-hand failure breadcrumb" "no" \
  "$([ -e "$AUTO_TMP/.auto-commit-failed" ] && echo yes || echo no)"

# A dirty tree that stages to nothing: another committer took the same changes, or the
# difference was stat-only. `git commit` calls that a failure, and a Stop hook that passes
# the verdict on tells the author their session broke when nothing did.
printf 'racing\n' >> "$AUTO_TMP/page.md"
git -C "$AUTO_TMP" add -A
git -C "$AUTO_TMP" commit -qm "another committer got there first"
before=$(git -C "$AUTO_TMP" rev-parse HEAD)
touch "$AUTO_TMP/page.md"
printf '{}\n' | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "a tree that stages to nothing is a no-op, not a failure" "0" "$rc"
assert "staging to nothing writes no breadcrumb" "no" \
  "$([ -e "$AUTO_TMP/.auto-commit-failed" ] && echo yes || echo no)"
assert "staging to nothing creates no commit" "$before" "$(git -C "$AUTO_TMP" rev-parse HEAD)"

# A blocked commit still has to be loud, or the branch above would swallow the gate.
mkdir -p "$AUTO_TMP/.git/hooks"
cat > "$AUTO_TMP/.git/hooks/pre-commit" <<'HOOK'
#!/usr/bin/env bash
echo "lint says no" >&2
exit 1
HOOK
chmod +x "$AUTO_TMP/.git/hooks/pre-commit"
printf 'a real change\n' >> "$AUTO_TMP/page.md"
printf '{}\n' | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "a blocked commit still fails loudly" "1" "$rc"
assert "a blocked commit leaves the breadcrumb" "yes" \
  "$([ -e "$AUTO_TMP/.auto-commit-failed" ] && echo yes || echo no)"
printf 'codex edit\n' >> "$AUTO_TMP/page.md"
rm -f "$AUTO_TMP/.auto-commit-failed"
before=$(git -C "$AUTO_TMP" rev-parse HEAD)
printf '{"hook_event_name":"Stop","turn_id":"t1","model":"m","stop_hook_active":false}\n' \
  | WIKI_ROOT="$AUTO_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "a Codex Stop payload is a clean no-op" "0" "$rc"
assert "a Codex Stop payload commits nothing" "$before" "$(git -C "$AUTO_TMP" rev-parse HEAD)"
assert "a Codex Stop payload leaves no breadcrumb" "no" \
  "$([ -e "$AUTO_TMP/.auto-commit-failed" ] && echo yes || echo no)"

rm -rf "$AUTO_TMP"

echo "--- auto-commit holds back a file over large_file_mb and commits the rest ---"
BIG_TMP="$(mktemp -d)"
git -C "$BIG_TMP" init -q
git -C "$BIG_TMP" config user.name test
git -C "$BIG_TMP" config user.email test@example.invalid
page_text initial > "$BIG_TMP/page.md"
cfg_set "$BIG_TMP" '{"auto_commit": true, "auto_push": false, "large_file_mb": 0.001}'
git -C "$BIG_TMP" add -A; git -C "$BIG_TMP" commit -qm initial
baseline_commit "$BIG_TMP"
head -c 4096 /dev/zero | tr '\0' 'x' > "$BIG_TMP/recording.mp4"
printf 'a small edit\n' >> "$BIG_TMP/page.md"
printf '{}\n' | WIKI_ROOT="$BIG_TMP" bash "$H/auto-commit.sh" >/dev/null 2>&1
assert "the large file is not committed" "no" \
  "$(git -C "$BIG_TMP" ls-tree -r --name-only HEAD | grep -qx recording.mp4 && echo yes || echo no)"
assert "the other change is" "yes" \
  "$(git -C "$BIG_TMP" show HEAD:page.md | grep -q 'a small edit' && echo yes || echo no)"
assert_contains "and the breadcrumb names the large file" "LARGE-FILE recording.mp4" \
  "$(cat "$BIG_TMP/.auto-commit-failed" 2>/dev/null)"
rm -rf "$BIG_TMP"

echo "--- a commit leaves a clean tree: the lint history is machine-local ---"
PC_TMP="$(mktemp -d)"
git -C "$PC_TMP" init -q
git -C "$PC_TMP" config user.name test
git -C "$PC_TMP" config user.email test@example.invalid
mkdir -p "$PC_TMP/hooks"
cp "$H/pre-commit" "$PC_TMP/hooks/pre-commit"
cp "$H/lint.sh" "$H/wiki-python.sh" "$H"/*.py "$PC_TMP/hooks/"
chmod +x "$PC_TMP/hooks/pre-commit" "$PC_TMP/hooks/lint.sh"
page_text page > "$PC_TMP/page.md"
git -C "$PC_TMP" add -A
python3 "$H/lint.py" --baseline "$PC_TMP" >/dev/null
rm -rf "$PC_TMP/.git/compendium"   # the baseline run logged a lint too; the commit below must be the first record
git -C "$PC_TMP" add -A
git -C "$PC_TMP" -c core.hooksPath=hooks commit -qm first >/dev/null 2>&1
assert "the lint history lives in the git dir" "1" \
  "$(wc -l < "$PC_TMP/.git/compendium/lint-history.tsv" | tr -d ' ')"
assert "so no commit carries it" "no" \
  "$(git -C "$PC_TMP" ls-tree -r --name-only HEAD | grep -q 'lint-history' && echo yes || echo no)"
assert "and the tree is clean afterwards" "" "$(git -C "$PC_TMP" status --porcelain)"
rm -rf "$PC_TMP"

echo "--- auto_push pushes only what is ahead of the upstream ---"
# A push with nothing to send is a network round trip on every turn (1.5 s measured), so the
# hook pushes only when HEAD is ahead; a commit a failed push left behind goes on the next turn.
PUSH_TMP="$(mktemp -d)"; git init -q --bare "$PUSH_TMP/remote.git"
git -C "$PUSH_TMP" init -q w; PW="$PUSH_TMP/w"
git -C "$PW" config user.name test; git -C "$PW" config user.email test@example.invalid
cfg_set "$PW" '{"auto_commit": true, "auto_push": true}'
page_text one > "$PW/page.md"; git -C "$PW" add -A; git -C "$PW" commit -qm one
baseline_commit "$PW"
git -C "$PW" remote add origin "$PUSH_TMP/remote.git"; git -C "$PW" push -qu origin HEAD 2>/dev/null
turn() { printf '{}\n' | WIKI_ROOT="$PW" bash "$H/auto-commit.sh" >/dev/null 2>&1; }
printf 'two\n' >> "$PW/page.md"; turn
assert "a new commit is pushed" "$(git -C "$PW" rev-parse HEAD)" "$(git -C "$PUSH_TMP/remote.git" rev-parse HEAD)"
git -C "$PW" remote set-url origin "$PUSH_TMP/missing.git"
turn
assert "a turn with nothing ahead does not push (an unreachable remote is never tried)" "no" \
  "$([ -e "$PW/.push-failed" ] && echo yes || echo no)"
printf 'three\n' >> "$PW/page.md"; turn
assert "a commit ahead is pushed, and a failure leaves the breadcrumb" "yes" \
  "$([ -e "$PW/.push-failed" ] && echo yes || echo no)"
git -C "$PW" remote set-url origin "$PUSH_TMP/remote.git"
turn
assert "the left-behind commit goes on the next clean turn" "$(git -C "$PW" rev-parse HEAD)" \
  "$(git -C "$PUSH_TMP/remote.git" rev-parse HEAD)"
assert "and the breadcrumb clears" "no" "$([ -e "$PW/.push-failed" ] && echo yes || echo no)"
rm -rf "$PUSH_TMP"

finish
