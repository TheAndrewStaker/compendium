#!/usr/bin/env bash
# org-residue scanner (tracked repo and strict maintainer modes) and release metadata.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- org-residue scan (scanner ships; terms live in a gitignored denylist) ---"
bash "$ROOT/scripts/check-no-org.sh" >/dev/null 2>&1; rc=$?
assert "org-residue scan passes on tracked repo" "0" "$rc"

echo "--- release metadata: one version source ---"
vers=$(python3 - "$ROOT" "$CORE" <<'EOF'
import json, os, sys
r, core = sys.argv[1:3]
c = json.load(open(os.path.join(core, ".claude-plugin", "plugin.json")))
m = json.load(open(os.path.join(r, ".claude-plugin", "marketplace.json")))
x = json.load(open(os.path.join(core, ".codex-plugin", "plugin.json")))
mk = any("version" in p for p in m.get("plugins", []))
same = "version" not in c or c["version"] == x.get("version")
print(f"{'dup' if mk else 'single'} {'agree' if same else 'differ'}")
EOF
)
assert "the marketplace entry carries no version (plugin.json is the source)" "single agree" "$vers"
assert "every hook command quotes the plugin root" "0" \
  "$(grep -c '"command": "\${CLAUDE_PLUGIN_ROOT}' "$CORE/hooks/hooks.json")"

echo "--- org-residue scan: strict maintainer modes (synthetic term) ---"
OS="$(mktemp -d)"; OR="$OS/repo"; mkdir -p "$OR/scripts"
cp "$ROOT/scripts/check-no-org.sh" "$OR/scripts/"
cp -R "$ROOT/scripts/maintainer-hooks" "$OR/scripts/"
printf '# synthetic\nzorblaxcorp\n' > "$OS/deny"
git -C "$OR" init -q; git -C "$OR" config user.name t; git -C "$OR" config user.email t@t
git -C "$OR" config llmwiki.orgDenylist "$OS/deny"
echo clean > "$OR/a.txt"; git -C "$OR" add -A; git -C "$OR" commit -qm base
scan() { bash "$OR/scripts/check-no-org.sh" "$@" >/dev/null 2>&1; echo $?; }
echo "ZorblaxCorp" > "$OR/a.txt"; git -C "$OR" add a.txt; echo clean > "$OR/a.txt"
assert "clean worktree passes the tree scan" "0" "$(scan)"
assert "a dirty index fails the staged scan" "1" "$(scan --strict --staged)"
git -C "$OR" reset -q
printf 'mention zorblaxcorp\n# zorblaxcorp in a comment line\n' > "$OS/msg"
assert "a forbidden commit message fails" "1" "$(scan --strict --msg "$OS/msg")"
printf 'clean subject\n# zorblaxcorp only in a comment\n' > "$OS/msg"
assert "message comment lines are ignored" "0" "$(scan --strict --msg "$OS/msg")"
echo zorblaxcorp > "$OR/b.txt"; git -C "$OR" add -A; git -C "$OR" commit -qm add --no-verify
git -C "$OR" rm -q b.txt; git -C "$OR" commit -qm remove --no-verify
assert "an older offending commit fails the range scan" "1" "$(scan --strict --range HEAD~2..HEAD)"
assert "the clean tip alone passes" "0" "$(scan --strict --range HEAD~1..HEAD)"
assert "range output never prints the term" "0" \
  "$(bash "$OR/scripts/check-no-org.sh" --strict --range HEAD~2..HEAD | grep -ci zorblax)"
git -C "$OR" config --unset llmwiki.orgDenylist
assert "strict mode fails without a denylist" "2" "$(scan --strict --staged)"
assert "non-strict mode skips without a denylist" "0" "$(scan --staged)"
printf 'bad[\n' > "$OS/deny2"
assert "strict mode fails on an invalid pattern" "2" "$(LLM_WIKI_ORG_DENYLIST="$OS/deny2" scan --strict)"
git -C "$OR" config llmwiki.orgDenylist "$OS/deny"
git -C "$OR" config core.hooksPath scripts/maintainer-hooks
echo zorblaxcorp > "$OR/c.txt"; git -C "$OR" add c.txt
git -C "$OR" commit -qm hook-blocked >/dev/null 2>&1; rc=$?
assert "the pre-commit hook blocks a forbidden staged file" "1" "$rc"
git -C "$OR" rm -q --cached c.txt; rm "$OR/c.txt"
git -C "$OR" commit -q --allow-empty -m "zorblaxcorp subject" >/dev/null 2>&1; rc=$?
assert "the commit-msg hook blocks a forbidden message" "1" "$rc"
git init -q --bare "$OS/remote.git"; git -C "$OR" remote add origin "$OS/remote.git"
git -C "$OR" push -q origin HEAD:refs/heads/main >/dev/null 2>&1; rc=$?
assert "the pre-push hook blocks history holding an old offending commit" "1" "$rc"
rm -rf "$OS"

finish
