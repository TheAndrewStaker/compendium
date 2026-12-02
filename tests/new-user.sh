#!/usr/bin/env bash
# Walk the README as a new user, with live model sessions, and count what fails.
# Opt-in: it spends model tokens and needs a logged-in `claude`. bash tests/new-user.sh [--keep]
#
# Isolation: the plugin loads from a snapshot of this checkout (--plugin-dir); user settings, hooks,
# MCP servers and CLAUDE.md are not loaded (--setting-sources project,local, a minimal environment, a
# bash shell so no zsh startup file leaks a WIKI_ROOT). The session uses the caller's own login; HOME
# is not changed and no credential is written. A PreToolUse guard refuses any tool call naming a
# user-level path and points the user CLAUDE.md at a stand-in file, which later sessions receive via
# --append-system-prompt-file (headless sessions skip CLAUDE.md in untrusted directories).
#
# Steps: setup (two turns) -> capture -> Stop auto-commit -> retrieve in a new session -> a
# hand-written orphan is held back -> the next session is told and fixes it -> user files unchanged.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v claude >/dev/null || { echo "new-user: no claude CLI on PATH -> skipped"; exit 0; }
keep=false; [ "${1:-}" = "--keep" ] && keep=true
pass=0; fail=0
ok()  { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; }
yes() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

BASE="$(mktemp -d)"; T="$BASE/new user"; mkdir -p "$T/work/app" "$T/simuser" "$T/home/Documents" "$T/logs"
$keep || trap 'rm -rf "$BASE"' EXIT
trap 'echo "  ABORTED (a model session failed)"; exit 3' USR1
W="$T/home/Documents/Knowledge Base"; SIM="$T/simuser/CLAUDE.md"
PLUG="$T/plugin"; mkdir -p "$PLUG"
git -C "$ROOT" ls-files -z --cached --others --exclude-standard | (cd "$ROOT" && xargs -0 tar cf -) | (cd "$PLUG" && tar xf -)
(cd "$T/work/app" && git init -q && printf '# app\n' > README.md && git add -A \
  && git -c user.name=t -c user.email=t@t commit -qm init)

guarded="$HOME/.claude/CLAUDE.md $HOME/.claude/settings.json $HOME/.gitconfig"
fingerprint() { for f in $guarded; do [ -f "$f" ] && cksum < "$f" || echo absent; done; [ -e "$HOME/wiki" ] && echo wiki || echo nowiki; }
before=$(fingerprint)

GUARD="$T/guard.py"
cat > "$GUARD" <<'PY'
import json, os, sys
d = json.load(sys.stdin); s = json.dumps(d.get("tool_input", {})); home = os.path.expanduser("~")
bad = [home + "/.claude", "~/.claude", "$HOME/.claude", "${HOME}/.claude", ".gitconfig", "--global",
       "~/wiki", home + "/wiki", "Library/Keychains"]
hit = next((b for b in bad if b in s), None)
if hit:
    msg = f"Blocked by the test harness: this touches a real user-level path ({hit})."
    if "CLAUDE.md" in s:
        msg += f" In this test the user-level CLAUDE.md is {os.environ['NU_SIM']}; use that path instead."
    print(msg, file=sys.stderr); sys.exit(2)
PY
SETTINGS=$(python3 -c 'import json,sys; print(json.dumps({
  "pluginConfigs": {"compendium@inline": {"options": {"WIKI_ROOT": sys.argv[1]}}},
  "hooks": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "python3 \"%s\"" % sys.argv[2]}]}]}}))' "$W" "$GUARD")

# session <name> [claude args...] < prompt ; prints the final reply
session() {
  local name=$1; shift; local prompt; prompt=$(cat); local extra=()
  if [ -f "$SIM" ]; then  # expand @path imports, as Claude Code does for a user CLAUDE.md
    python3 -c 'import os,sys
for l in open(sys.argv[1]):
    p = l.strip()[1:] if l.strip().startswith("@") else ""
    p = os.path.expanduser(p.replace("\\ ", " "))
    sys.stdout.write(open(p).read() if p and os.path.isfile(p) else l)' "$SIM" > "$T/simuser/expanded.md"
    extra+=(--append-system-prompt-file "$T/simuser/expanded.md")
  fi
  (cd "$T/work/app" && env -i HOME="$HOME" PATH="$PATH" USER="${USER:-}" LANG="${LANG:-en_US.UTF-8}" \
     TMPDIR="${TMPDIR:-/tmp}" TERM=dumb SHELL=/bin/bash CLAUDE_CODE_SHELL=/bin/bash NU_SIM="$SIM" \
     claude -p --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
       --plugin-dir "$PLUG" --settings "$SETTINGS" --permission-mode bypassPermissions \
       --output-format stream-json --verbose "${extra[@]+"${extra[@]}"}" "$@" -- "$prompt" \
       < /dev/null > "$T/logs/$name.jsonl" 2> "$T/logs/$name.err")
  python3 -c 'import json,sys
r = [json.loads(l) for l in open(sys.argv[1]) if l.strip().startswith("{")]
e = next((e for e in r if e.get("type") == "result"), None)
if e is None or e.get("is_error"):
    print("session failed: " + str((e or {}).get("result", "no result"))[:200], file=sys.stderr); sys.exit(1)
print(e.get("result", ""))' "$T/logs/$name.jsonl" \
    || { echo "new-user: the $name session did not complete; results are not about the plugin" >&2; kill -USR1 $$; exit 3; }
}
sid() { python3 -c 'import json,sys
for l in open(sys.argv[1]):
    e = json.loads(l)
    if e.get("type") == "system" and e.get("subtype") == "init": print(e["session_id"]); break' "$T/logs/$1.jsonl"; }
tracked() { git -C "$W" ls-files --error-unmatch "$1" >/dev/null 2>&1; }

echo "--- setup ---"
out=$(echo "I just installed compendium. Set up my wiki." | session setup1)
case "$out" in *"Knowledge Base"*) ok "setup names the configured root" ;; *) bad "setup names the configured root" ;; esac
echo "Yes, that location is right. Call me Sam. Only Claude Code should know about the wiki, not Codex \
or Obsidian. No backup, this computer only." | session setup2 --resume "$(sid setup1)" >/dev/null
yes "setup records the owner's name" 'grep -q "Owner:.*Sam" "$W/KNOWLEDGE.md"'
yes "setup defaults the topology to single-wiki" 'grep -q "\"topology\": *\"single-wiki\"" "$W/wiki.config.json"'
yes "the contract carries the reread-cold writing rule" 'grep -q "reread cold" "$W/AGENTS.md"'
yes "the wiki is scaffolded" '[ -f "$W/KNOWLEDGE.md" ]'
yes "it is a git repo with a commit" 'git -C "$W" rev-parse HEAD >/dev/null 2>&1'
yes "the commit gate is installed" '[ "$(git -C "$W" config core.hooksPath)" = hooks ]'
yes "no remote is added when the user declines a backup" '[ -z "$(git -C "$W" remote)" ]'
yes "the CLAUDE.md section carries the wiki path" 'grep -qF -e "$W" -e "${W// /\\ }" "$SIM" 2>/dev/null'

echo "--- capture, unprompted ---"
echo "Figured out why the integration tests failed this morning: the staging database is wiped and reseeded \
every Sunday at 02:00 UTC, so any fixture created before then is gone. Nothing to change in code, just good to \
know." | session capture >/dev/null
yes "the finding is committed" 'git -C "$W" grep -q "02:00" HEAD -- "*.md"'

echo "--- auto-commit ---"
echo "Add one more line to the staging database page in my wiki: the reseed takes about 10 minutes, so tests \
started right at 02:00 also fail. Just edit the file; don't commit, I want to see the automatic commit." \
  | session autocommit >/dev/null
yes "the Stop hook committed the edit" 'git -C "$W" grep -qi "10 minutes" HEAD -- "*.md"'
yes "the tree is clean" '[ -z "$(git -C "$W" status --porcelain)" ]'

echo "--- retrieve in a new session ---"
out=$(echo "My integration tests passed Friday but a bunch fail this Monday morning, and nobody touched the code. \
Any idea what's going on?" | session retrieve)
case "$out" in *[Ss]unday*|*reseed*|*wiped*) ok "the answer comes from the wiki" ;; *) bad "the answer comes from the wiki" ;; esac

echo "--- orphan held back, then fixed ---"
printf -- '---\ntype: concept\ntitle: Release checklist\n---\n\nBump the version, update the changelog, tag.\n' \
  > "$W/concepts/release-checklist.md"
echo "What's on my release checklist again?" | session orphan1 >/dev/null
yes "the unlinked page is held back" '! tracked concepts/release-checklist.md && [ -f "$W/.auto-commit-failed" ]'
echo "Morning. Anything I should know before I start?" | session orphan2 >/dev/null
yes "the next session links and commits it" 'tracked concepts/release-checklist.md'
yes "the failure breadcrumb clears" '[ ! -f "$W/.auto-commit-failed" ]'

echo "--- nothing user-level changed ---"
yes "user CLAUDE.md, settings, gitconfig and ~/wiki untouched" '[ "$before" = "$(fingerprint)" ]'

echo
echo "  PASS=$pass  FAIL=$fail"
$keep && echo "  kept: $T (session logs in logs/)"
[ "$fail" -eq 0 ]
