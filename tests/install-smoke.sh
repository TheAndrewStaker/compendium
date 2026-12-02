#!/usr/bin/env bash
# Install the plugins the way a new user does, then prove they work from the installed copy; and
# walk the 0.2 rename path (docs/MIGRATING-0.2.md steps 4-6) from an old single-plugin install.
# Opt-in (needs the `claude` CLI; no network, no login): bash tests/install-smoke.sh
#
# Isolation: an absolute temporary CLAUDE_CONFIG_DIR and WIKI_ROOT. HOME is never changed and no
# model session starts, so no credential is read or written. The temp path contains a space, which
# catches unquoted hook commands.
#
# Checks:
# - the local marketplace lists both plugins; installing the add-on alone pulls in core
#   (dependency); core registers every skill and 3 hook events, the add-on its 2 skills and none;
# - the installed SessionStart and Stop hooks work against a wiki scaffolded from the installed copy;
# - a git-hosted install receives a new commit (no manifest version, so each commit is a version);
# - rename path: an old `llm-wiki-plugin@llm-wiki-plugin` install (the last single-plugin commit),
#   then the new marketplace and both plugins, then the old one uninstalled: only the new plugins
#   are enabled (no hook runs twice), and WIKI_ROOT is read from `compendium@compendium`.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v claude >/dev/null || { echo "install-smoke: no claude CLI on PATH -> skipped"; exit 0; }
pass=0; fail=0
ok()  { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected $2, got $3)"; fi; }
has() { if printf '%s' "$3" | grep -qF -- "$2"; then ok "$1"; else bad "$1 (missing: $2)"; fi; }
lacks() { if printf '%s' "$3" | grep -qF -- "$2"; then bad "$1 (found: $2)"; else ok "$1"; fi; }

BASE="$(mktemp -d)"; S="$BASE/smoke dir"; mkdir -p "$S"
trap 'rm -rf "$BASE"' EXIT
fresh_config() { export CLAUDE_CONFIG_DIR="$S/cfg-$1"; mkdir -p "$CLAUDE_CONFIG_DIR"
  case "$CLAUDE_CONFIG_DIR" in "$HOME"/.claude*) echo "install-smoke: refusing a real config dir"; exit 2 ;; esac; }
fresh_config new
commit() { git -C "$1" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit -qm "$2"; }

# What would ship: tracked and not-yet-added files, ignored ones excluded, as they are on disk.
SRC="$S/src/repo"; mkdir -p "$SRC"
git -C "$ROOT" ls-files -z --cached --others --exclude-standard | (cd "$ROOT" && xargs -0 tar cf -) | (cd "$SRC" && tar xf -)
CORE="$SRC/plugins/compendium"; WT="$SRC/plugins/compendium-worktrack"

echo "--- local marketplace install ---"
claude plugin marketplace add "$SRC" >/dev/null 2>&1; check "marketplace add" "0" "$?"
claude plugin install compendium-worktrack@compendium >/dev/null 2>&1; check "install the add-on" "0" "$?"
list=$(claude plugin list 2>&1)
has "installing the add-on installs core (dependency)" "compendium@compendium" "$list"
details=$(claude plugin details compendium@compendium 2>&1)
nskills=$(find "$CORE/skills" -mindepth 2 -maxdepth 2 -name SKILL.md | wc -l | tr -d ' ')
has "core: all $nskills skills registered" "Skills ($nskills)" "$details"
has "core: three hook events registered" "Hooks (3)" "$details"
for d in "$CORE"/skills/*/; do s=$(basename "$d"); has "core skill $s listed" "$s" "$details"; done
wdetails=$(claude plugin details compendium-worktrack@compendium 2>&1)
has "add-on: its 2 skills registered" "Skills (2)" "$wdetails"
has "add-on: no hooks" "Hooks (0)" "$wdetails"

echo "--- installed hooks run as the harness runs them ---"
W="$S/my wiki"
out=$(python3 "$CORE/bin/wiki-scaffold" "$W" 2>&1); check "scaffold from the installed copy" "0" "$?"
git -C "$W" init -q; git -C "$W" config core.hooksPath hooks
git -C "$W" add -A; git -C "$W" -c user.name=t -c user.email=t@t commit -qm scaffold >/dev/null 2>&1
check "scaffolded wiki commits through its gate" "0" "$?"
hookcmd() { # hookcmd <event>: the command string from the installed hooks.json, root substituted
  python3 - "$CORE/hooks/hooks.json" "$1" "$CORE" <<'EOF'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"][sys.argv[2]][0]["hooks"][0]["command"]
print(h.replace("${CLAUDE_PLUGIN_ROOT}", sys.argv[3]))
EOF
}
start=$(cd "$W" && printf '{"session_id":"smoke","hook_event_name":"SessionStart","source":"startup"}' \
  | CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$W" WIKI_ROOT="$W" sh -c "$(hookcmd SessionStart)" 2>&1)
check "SessionStart hook exits 0 from a spaced path" "0" "$?"
has "SessionStart hook states the wiki root" "wiki root:" "$start"
echo "smoke" > "$W/notes/smoke.md"
(cd "$W" && printf '{"session_id":"smoke","hook_event_name":"Stop","stop_hook_active":true}' \
  | CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$W" WIKI_ROOT="$W" sh -c "$(hookcmd Stop)" >/dev/null 2>&1)
rc=$?
check "Stop hook runs from a spaced path (no 126/127)" "yes" "$([ "$rc" -ne 126 ] && [ "$rc" -ne 127 ] && echo yes || echo no)"
git -C "$W" add -A; git -C "$W" -c user.name=t -c user.email=t@t commit -qm smoke >/dev/null 2>&1
out=$(python3 "$WT/bin/worktrack" setup --stage --root "$W" 2>&1) && \
  out=$(python3 "$WT/bin/worktrack" setup --finish --root "$W" 2>&1)
check "worktrack setup from the installed add-on" "0" "$?"

echo "--- git-hosted install: updates reach the user ---"
G="$S/hosted"; mkdir -p "$G/mkt/.claude-plugin"; cp -R "$CORE" "$G/plugin"
git -C "$G/plugin" init -q; git -C "$G/plugin" add -A; commit "$G/plugin" v1
printf '{"name":"smoke","owner":{"name":"t"},"plugins":[{"name":"compendium","source":{"source":"url","url":"file://%s"}}]}\n' \
  "$G/plugin" > "$G/mkt/.claude-plugin/marketplace.json"
claude plugin marketplace add "$G/mkt" >/dev/null 2>&1
claude plugin install compendium@smoke >/dev/null 2>&1; check "hosted install" "0" "$?"
C="$CLAUDE_CONFIG_DIR/plugins/cache/smoke/compendium"
echo change > "$G/plugin/SMOKE"; git -C "$G/plugin" add -A; commit "$G/plugin" v2
claude plugin update compendium@smoke >/dev/null 2>&1
check "a new commit is delivered" "1" "$(ls "$C"/*/SMOKE 2>/dev/null | wc -l | tr -d ' ')"
for m in "$CORE" "$WT"; do
  if python3 -c 'import json,sys; sys.exit("version" in json.load(open(sys.argv[1])))' \
       "$m/.claude-plugin/plugin.json"; then
    ok "$(basename "$m"): the Claude manifest carries no version (commit is the version)"
  else
    bad "$(basename "$m"): the manifest sets a version: bump it on every shipped change or updates stall"
  fi
done

echo "--- rename path: llm-wiki-plugin@llm-wiki-plugin -> compendium@compendium ---"
# The last single-plugin commit: the tag once it exists, else the newest commit (any parent line)
# that still has a root hooks/hooks.json. (The newest commit to *touch* that file is the one that
# removed it, and commits that never touched it are skipped by a path-limited rev-list.)
OLD_REF=$(git -C "$ROOT" rev-parse -q --verify pre-split 2>/dev/null)
if [ -z "$OLD_REF" ]; then
  for c in $(git -C "$ROOT" rev-list --date-order HEAD | head -200); do
    if git -C "$ROOT" cat-file -e "$c:hooks/hooks.json" 2>/dev/null; then OLD_REF=$c; break; fi
  done
fi
if [ -z "$OLD_REF" ] || ! git -C "$ROOT" cat-file -e "$OLD_REF:hooks/hooks.json" 2>/dev/null; then
  bad "no single-plugin commit to start the rename path from"
else
  fresh_config rename
  OLD="$S/old/repo"; mkdir -p "$OLD"; git -C "$ROOT" archive "$OLD_REF" | tar -x -C "$OLD"
  claude plugin marketplace add "$OLD" >/dev/null 2>&1; check "old marketplace add" "0" "$?"
  claude plugin install llm-wiki-plugin@llm-wiki-plugin >/dev/null 2>&1; check "old install" "0" "$?"
  echo '{"WIKI_ROOT":"/old/root"}' | claude plugin configure llm-wiki-plugin@llm-wiki-plugin --values-stdin >/dev/null 2>&1
  claude plugin marketplace add "$SRC" >/dev/null 2>&1; check "new marketplace added beside the old" "0" "$?"
  claude plugin install compendium@compendium >/dev/null 2>&1; check "install compendium" "0" "$?"
  claude plugin install compendium-worktrack@compendium >/dev/null 2>&1; check "install the add-on" "0" "$?"
  echo "{\"WIKI_ROOT\":\"$W\"}" | claude plugin configure compendium@compendium --values-stdin >/dev/null 2>&1
  check "configure the new install" "0" "$?"
  both=$(claude plugin list 2>&1)
  has "the old install keeps working until removed" "llm-wiki-plugin@llm-wiki-plugin" "$both"
  claude plugin uninstall llm-wiki-plugin@llm-wiki-plugin >/dev/null 2>&1; check "uninstall the old" "0" "$?"
  list=$(claude plugin list 2>&1)
  lacks "the old plugin is gone (no hook runs twice)" "llm-wiki-plugin@" "$list"
  has "compendium is installed" "compendium@compendium" "$list"
  has "the add-on is installed" "compendium-worktrack@compendium" "$list"
  root=$(python3 - "$CLAUDE_CONFIG_DIR/settings.json" <<'EOF'
import json, sys
c = json.load(open(sys.argv[1])).get("pluginConfigs", {})
print((c.get("compendium@compendium") or {}).get("options", {}).get("WIKI_ROOT", ""))
EOF
)
  check "WIKI_ROOT is read from compendium@compendium" "$W" "$root"
fi

echo "======================================"
echo "  PASS=$pass  FAIL=$fail"
[ "$fail" -eq 0 ]
