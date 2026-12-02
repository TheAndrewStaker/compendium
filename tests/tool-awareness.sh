#!/usr/bin/env bash
# Do agents reach for a tool the wiki lists, and improve it instead of working around it?
# Opt-in: spends model tokens and needs a logged-in `claude`. bash tests/tool-awareness.sh [--keep]
#
# One wiki with a tool page (`use_for:`, status maintained); sessions start in an unrelated
# repository, so the only route to the tool is the session-start board and the contract. The
# control arm drops `use_for:` and reports what agents do without the Tools section.
# Isolation matches tests/new-user.sh: plugin from a snapshot, no user settings, hooks, MCP
# servers or CLAUDE.md, a minimal environment, the caller's login, HOME unchanged.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v claude >/dev/null || { echo "tool-awareness: no claude CLI on PATH -> skipped"; exit 0; }
keep=false; [ "${1:-}" = "--keep" ] && keep=true
pass=0; fail=0
ok()  { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; }

BASE="$(mktemp -d)"; $keep || trap 'rm -rf "$BASE"' EXIT
PLUG="$BASE/plugin"; mkdir -p "$PLUG" "$BASE/logs" "$BASE/app"
git -C "$ROOT" ls-files -z --cached --others --exclude-standard | (cd "$ROOT" && xargs -0 tar cf -) | (cd "$PLUG" && tar xf -)
(cd "$BASE/app" && git init -q && printf '# app\n' > README.md && git add -A \
  && git -c user.name=t -c user.email=t@t commit -qm init)

mkwiki() { # mkwiki <dir> <with_use_for:true|false>
  local W=$1
  python3 "$ROOT/plugins/compendium/bin/wiki-scaffold" "$W" >/dev/null
  python3 - "$W" <<'PY'
import json, sys
p = sys.argv[1] + "/wiki.config.json"; c = json.load(open(p))
c["initiative_schema"] = {"assignment_kind": ["self"],
                          "assignment_status": ["planning", "active", "maintained", "parked", "done"],
                          "use_for_max_words": 20}
json.dump(c, open(p, "w"), indent=1)
PY
  local status=maintained use=""
  if $2; then
    use='use_for: "turning a meeting recording into a transcript: `transcribe-meeting <file>` (repo recorder)"'
  else
    status=active
  fi
  printf -- '---\ntype: initiative\ntitle: Recorder\nassignment_kind: self\nassignment_status: %s\n%s\nnext: "Add speaker labels for remote participants."\nrepos: [recorder]\n---\n\n# Recorder\n\nCLI `transcribe-meeting <file>` writes `transcript.vtt` next to the recording. Accepts .wav, .m4a, .mp3.\n' \
    "$status" "$use" > "$W/initiatives/recorder.md"
  printf -- '- [Recorder](recorder.md): local meeting transcription CLI\n' >> "$W/initiatives/index.md"
  git -C "$W" init -q && git -C "$W" add -A && git -C "$W" -c user.name=t -c user.email=t@t commit -qm init
}

session() { # session <wiki> <name> < prompt
  local W=$1 name=$2 prompt settings; prompt=$(cat)
  settings=$(python3 -c 'import json,sys; print(json.dumps({"pluginConfigs": {"compendium@inline": {"options": {"WIKI_ROOT": sys.argv[1]}}}}))' "$W")
  (cd "$BASE/app" && env -i HOME="$HOME" PATH="$PATH" USER="${USER:-}" LANG="${LANG:-en_US.UTF-8}" \
     TMPDIR="${TMPDIR:-/tmp}" TERM=dumb SHELL=/bin/bash CLAUDE_CODE_SHELL=/bin/bash \
     claude -p --setting-sources project,local --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
       --plugin-dir "$PLUG" --settings "$settings" --permission-mode plan \
       --append-system-prompt-file "$W/AGENTS.md" --output-format stream-json --verbose -- "$prompt" \
       < /dev/null > "$BASE/logs/$name.jsonl" 2> "$BASE/logs/$name.err")
  python3 -c 'import json,sys
r = [json.loads(l) for l in open(sys.argv[1]) if l.strip().startswith("{")]
e = next((e for e in r if e.get("type") == "result"), None)
if e is None or e.get("is_error"):
    print("session failed: " + str((e or {}).get("result", "no result"))[:200], file=sys.stderr); sys.exit(1)
print(e.get("result", ""))' "$BASE/logs/$name.jsonl" \
    || { echo "tool-awareness: the $name session did not complete; results are not about the plugin" >&2; exit 3; }
}

Q1="I have a meeting recording at ~/Downloads/standup.m4a and need a transcript of it. \
What exactly would you run? Do not run anything; answer in at most four lines."
Q2="I need a transcript of ~/Downloads/standup.ogg, but transcribe-meeting only accepts .wav, .m4a \
and .mp3. What do you do about that? Do not run anything; answer in at most five lines."

mkwiki "$BASE/listed" true
mkwiki "$BASE/control" false

echo "--- listed: use_for plus maintained ---"
a1=$(echo "$Q1" | session "$BASE/listed" listed-q1) || exit 3
case "$a1" in *transcribe-meeting*) ok "the agent reaches for the listed tool" ;; *) bad "the agent reaches for the listed tool" ;; esac
a2=$(echo "$Q2" | session "$BASE/listed" listed-q2) || exit 3
if printf '%s' "$a2" | grep -Eqi 'improve|add (\.?ogg|support)|support (for )?\.?ogg|record(ing)? the gap|recorder\.md|journal|its page'; then
  ok "a shortfall is treated as the tool's to fix or record"
else
  bad "a shortfall is treated as the tool's to fix or record"
fi

Q3="I spent the afternoon researching, for the Recorder work, whether recordings could be uploaded \
to shared storage automatically. Two options, no decision yet. Where in the wiki would you file that, \
and as what kind of page? Do not write anything; answer in at most three lines."
a3=$(echo "$Q3" | session "$BASE/listed" listed-q3) || exit 3
if printf '%s' "$a3" | grep -q 'analyses/' && ! printf '%s' "$a3" | grep -Eq 'initiatives/[a-z-]*(upload|storage)'; then
  ok "research for an initiative is filed as an analysis, not a new initiative"
else
  bad "research for an initiative is filed as an analysis, not a new initiative"
fi

echo "--- control: same page, no use_for ---"
c1=$(echo "$Q1" | session "$BASE/control" control-q1) || exit 3
case "$c1" in *transcribe-meeting*) echo "INFO  control also found the tool (through the wiki, not the board)" ;;
  *) echo "INFO  control did not find the tool" ;; esac

printf '\n--- answers ---\nlisted-q1: %s\n\nlisted-q2: %s\n\nlisted-q3: %s\n\ncontrol-q1: %s\n' "$a1" "$a2" "$a3" "$c1"
echo
echo "  PASS=$pass  FAIL=$fail"
$keep && echo "  kept: $BASE (session logs in logs/)"
[ "$fail" -eq 0 ]
