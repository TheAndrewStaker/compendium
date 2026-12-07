#!/usr/bin/env bash
# Antigravity CLI (plan G0-G4): the hook bodies keep Claude Code's contract and hooks/harness.py
# translates at the process boundary. No harness is installed here, so this section is the
# contract: payload fixtures in Antigravity's camelCase shape, the output shapes its docs
# specify (antigravity.google/docs/hooks.md), and the manifest it loads. The load-bearing case is
# the block: Antigravity fails OPEN on a non-zero exit, so an exit 2 there would let a turn end
# with the wiki uncommitted; the block must be {"decision":"continue"} at exit 0.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

FW="$(mktemp -d)/wiki"
mkdir -p "$FW"/{notes,hooks}
cp -r "$H"/* "$FW/hooks/" 2>/dev/null
chmod +x "$FW"/hooks/*.sh "$FW"/hooks/*.py "$FW/hooks/pre-commit" 2>/dev/null
printf '{"auto_commit": true, "auto_push": false}\n' > "$FW/wiki.config.json"
printf -- '---\ntype: index\ntitle: K\n---\n[a](notes/alpha.md) [b](notes/beta.md)\n' > "$FW/KNOWLEDGE.md"
for n in alpha beta; do
  printf -- '---\ntype: notes\ntitle: %s\n---\nbody [k](../KNOWLEDGE.md)\n' "$n" > "$FW/notes/$n.md"
done
printf '/.auto-commit-failed\n' > "$FW/.gitignore"
git -C "$FW" init -q
git -C "$FW" config user.name t; git -C "$FW" config user.email t@t
git -C "$FW" config core.hooksPath hooks
# the fixture is untidy (no review dates, no folder index): record that backlog so the gate passes
git -C "$FW" add -A && python3 "$H/lint.py" --baseline "$FW" >/dev/null && git -C "$FW" add -A && git -C "$FW" commit -qm init >/dev/null 2>&1
TR="$(dirname "$FW")/transcript.jsonl"
J() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }

echo "--- detection ---"
det() { printf '%s' "$1" | python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import harness; print(harness.detect(sys.stdin.read(), {}))" "$H"; }
assert "camelCase payload is Antigravity" "antigravity" "$(det '{"hookEventName":"Stop","conversationId":"c1"}')"
assert "a Codex payload is Codex" "codex" "$(det '{"turn_id":"t","model":"m"}')"
assert "a Claude payload is Claude" "claude" "$(det '{"hook_event_name":"Stop","transcript_path":"x"}')"
assert "a Claude payload stays Claude with an agy variable leaked into the env" "claude" \
  "$(printf '{"hook_event_name":"Stop","session_id":"s"}' | ANTIGRAVITY_CONVERSATION_ID=c1 python3 -c "import os,sys; sys.path.insert(0, sys.argv[1]); import harness; print(harness.detect(sys.stdin.read()))" "$H")"
assert "early agy builds (no hookEventName) by env" "antigravity" \
  "$(printf '{}' | ANTIGRAVITY_CONVERSATION_ID=c1 python3 -c "import os,sys; sys.path.insert(0, sys.argv[1]); import harness; print(harness.detect(sys.stdin.read()))" "$H")"
norm=$(printf '%s' '{"hookEventName":"Stop","transcriptPath":"/t.jsonl","continuationActive":true,"modelName":"gemini","model":"x"}' \
  | python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import harness; print(harness.normalize(sys.stdin.read()))" "$H")
assert "continuationActive becomes stop_hook_active" "True" "$(printf '%s' "$norm" | J 'd["stop_hook_active"]')"
assert "transcriptPath becomes transcript_path" "/t.jsonl" "$(printf '%s' "$norm" | J 'd["transcript_path"]')"
assert "nothing else passes (no Codex-looking model key)" "0" "$(printf '%s' "$norm" | grep -c '"model')"
nrm() { printf '%s' "$1" | python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import harness; print(harness.normalize(sys.stdin.read()))" "$H"; }
assert "a ~ transcript path is expanded" "0" "$(nrm '{"transcriptPath":"~/t.jsonl"}' | grep -c '"~')"
assert "a user-cancelled stop is never blocked" "True" \
  "$(nrm '{"terminationReason":"USER_CANCELED","continuationActive":false}' | J 'd["stop_hook_active"]')"
assert "a stop that ended on its own may be" "False" \
  "$(nrm '{"terminationReason":"NO_TOOL_CALL","continuationActive":false}' | J 'd["stop_hook_active"]')"

echo "--- SessionStart: injectSteps, not hookSpecificOutput ---"
out=$(printf '{"hookEventName":"SessionStart","conversationId":"c1","cwd":"%s"}' "$FW" \
  | WIKI_ROOT="$FW" bash "$H/session-status.sh" 2>/dev/null); rc=$?
assert "exit 0" "0" "$rc"
assert_contains "the wiki root reaches the agent as a system step" "wiki root:" \
  "$(printf '%s' "$out" | J 'd["injectSteps"][0]["systemMessage"]["systemMessage"]')"
assert "no Claude-only key" "0" "$(printf '%s' "$out" | grep -c hookSpecificOutput)"
out=$(printf '{"hook_event_name":"SessionStart"}' | WIKI_ROOT="$FW" bash "$H/session-status.sh" 2>/dev/null)
assert_contains "Claude Code still gets hookSpecificOutput" "hookSpecificOutput" "$out"
out=$(printf '{"hook_event_name":"SessionStart"}' | ANTIGRAVITY_CONVERSATION_ID=c1 WIKI_ROOT="$FW" bash "$H/session-status.sh" 2>/dev/null)
assert_contains "even with an agy variable in the env" "hookSpecificOutput" "$out"
NW="$(dirname "$FW")/nowiki"
out=$(printf '{"hookEventName":"SessionStart"}' | WIKI_ROOT="$NW" bash "$H/session-status.sh" 2>/dev/null)
assert_contains "no wiki yet: the launcher's own line speaks Antigravity" "wiki-setup" \
  "$(printf '%s' "$out" | J 'd["injectSteps"][0]["systemMessage"]["systemMessage"]')"
assert_contains "and names the agy fix, not claude plugin configure" "WIKI_ROOT=<path> in the environment agy" "$out"
mkdir -p "$NW"; printf 'x\n' > "$NW/file.txt"
out=$(printf '{"hookEventName":"SessionStart"}' | WIKI_ROOT="$NW" bash "$H/session-status.sh" 2>/dev/null)
assert_contains "a wrong root reaches Antigravity in one step" "is not a wiki" \
  "$(printf '%s' "$out" | J 'd["injectSteps"][0]["systemMessage"]["systemMessage"]')"
out=$(printf '{"hook_event_name":"SessionStart"}' | WIKI_ROOT="$NW" bash "$H/session-status.sh" 2>/dev/null)
assert_contains "and Claude Code keeps both channels" '"systemMessage": "compendium: the wiki root' "$out"
out=$(printf '{"hook_event_name":"SessionStart","cwd":"\xff"}' | WIKI_ROOT="$FW" bash "$H/session-status.sh" 2>/dev/null)
assert "a non-UTF-8 payload byte does not drop the report" "0" "$(printf '%s' "$out" | grep -c 'Python 3 not found or failed')"

echo "--- Stop: a clean commit, then a block rendered as decision:continue at exit 0 ---"
printf -- '---\ntype: notes\ntitle: alpha\n---\nnew finding [k](../KNOWLEDGE.md)\n' > "$FW/notes/alpha.md"
out=$(printf '{"hookEventName":"Stop","conversationId":"c1","transcriptPath":"%s","continuationActive":false}' "$TR" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>/dev/null); rc=$?
assert "a clean Stop exits 0" "0" "$rc"
assert "and allows the stop with {}" "{}" "$out"
assert "the change is committed" "" "$(git -C "$FW" status --porcelain -- notes)"
printf '%s\n' "{\"step_index\":3,\"type\":\"PLANNER_RESPONSE\",\"tool_calls\":[{\"name\":\"write_file\",\"args\":{\"Path\":\"$FW/notes/beta.md\",\"Content\":\"x\"}}]}" > "$TR"
assert "an Antigravity write_file is attributed" "notes/beta.md" "$(python3 "$H/session-touched.py" "$TR" "$FW" notes/beta.md)"
TQ="$(dirname "$FW")/quoted.jsonl"
printf '%s\n' "{\"type\":\"PLANNER_RESPONSE\",\"tool_calls\":[{\"name\":\"write_file\",\"args\":{\"Path\":\"\\\"$FW/notes/beta.md\\\"\"}}]}" > "$TQ"
assert "so is the JSON-encoded arg shape (\"\\\"path\\\"\")" "notes/beta.md" "$(python3 "$H/session-touched.py" "$TQ" "$FW" notes/beta.md)"
printf '%s\n' "{\"type\":\"PLANNER_RESPONSE\",\"tool_calls\":[{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"echo x > notes/beta.md\"}}]}" > "$TQ"
assert "and a run_command redirect" "notes/beta.md" "$(python3 "$H/session-touched.py" "$TQ" "$FW" notes/beta.md)"
printf -- '---\ntype: notes\ntitle: beta\n---\nbody [gone](missing.md) [k](../KNOWLEDGE.md)\n' > "$FW/notes/beta.md"
head0=$(git -C "$FW" rev-parse HEAD)
out=$(printf '{"hookEventName":"Stop","conversationId":"c1","transcriptPath":"%s","continuationActive":false}' "$TR" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>/dev/null); rc=$?
assert "the block exits 0 (non-zero would fail open)" "0" "$rc"
assert "decision is continue" "continue" "$(printf '%s' "$out" | J 'd["decision"]')"
assert_contains "the reason names the failing line" "BROKEN LINK notes/beta.md -> missing.md" "$(printf '%s' "$out" | J 'd["reason"]')"
assert "nothing is committed on a block" "$head0" "$(git -C "$FW" rev-parse HEAD)"
out=$(printf '{"hookEventName":"Stop","conversationId":"c1","transcriptPath":"%s","continuationActive":true}' "$TR" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>/dev/null); rc=$?
assert "a continuation is never blocked again (no loop)" "{}" "$out"
assert "it exits 0 too" "0" "$rc"
TT="$(dirname "$FW")/tilde-$$.jsonl"; cp "$TR" "$HOME/.compendium-t52-$$.jsonl"
out=$(printf '{"hookEventName":"Stop","conversationId":"c1","transcriptPath":"~/.compendium-t52-%s.jsonl","continuationActive":false}' "$$" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>/dev/null)
rm -f "$HOME/.compendium-t52-$$.jsonl"
assert "a ~ transcript path still blocks the writer" "continue" "$(printf '%s' "$out" | J 'd["decision"]')"
out=$(printf '{"hookEventName":"Stop","conversationId":"c1","transcriptPath":"%s","continuationActive":false,"terminationReason":"USER_CANCELED"}' "$TR" \
  | WIKI_ROOT="$FW" bash "$H/auto-commit.sh" 2>/dev/null)
assert "a cancelled turn is not forced on" "{}" "$out"
rm -rf "$(dirname "$FW")"

echo "--- render: every Stop outcome is exit 0 ---"
rend() { python3 -c "import sys,json; sys.path.insert(0, sys.argv[1]); import harness; print(json.dumps(harness.render(*json.loads(sys.argv[2]))))" "$H" "$1"; }
assert "a hook crash is not a block" '[0, "{}", "boom\n"]' "$(rend '["Stop", 1, "", "boom\n"]')"
# In a variable: bash 3.2 (macOS) brace-expands a quoted {a},{b} inside "$( )".
note='["Stop", 0, "{\"hookSpecificOutput\":{\"additionalContext\":\"ctx\"},\"systemMessage\":\"wiki: w\"}", ""]'
assert "a note goes to stderr, the stop is allowed" '[0, "{}", "ctx\nwiki: w\n"]' "$(rend "$note")"

echo "--- the manifest Antigravity loads ---"
python3 - "$ROOT" <<'PYEOF'
import json, os, re, sys
root = sys.argv[1]
m = json.load(open(os.path.join(root, ".antigravity-plugin/plugin.json"), encoding="utf-8"))
allowed = {"$schema", "name", "displayName", "description", "version", "disabled", "logo",
           "suggestedPrompts", "skills", "author", "homepage", "repository", "license", "keywords",
           "extensions"}
assert set(m) <= allowed, set(m) - allowed                    # additionalProperties: false
assert re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", m["name"])
for d in m["skills"]:
    assert os.path.isdir(os.path.join(root, d)), d
h = json.load(open(os.path.join(root, "hooks.json"), encoding="utf-8"))
events = {"SessionStart", "PreToolUse", "PostToolUse", "PreInvocation", "PostInvocation", "Stop"}
for group, spec in h.items():
    for ev, handlers in spec.items():
        if ev == "enabled":
            continue
        assert ev in events, ev                               # no SessionEnd in Antigravity
        for x in handlers:
            assert "hooks" not in x and "matcher" not in x, x # flat for these events
            assert "CLAUDE_PLUGIN_ROOT" not in x["command"]   # never expanded there
            rel = x["command"].split()[-1]
            assert os.path.isfile(os.path.join(root, rel)), rel  # cwd is the plugin root
            assert isinstance(x.get("timeout", 30), int)      # seconds
print("manifest-ok")
PYEOF
assert "the manifest and root hooks.json fit Antigravity's schema" "0" "$?"
cmd=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['compendium']['SessionStart'][0]['command'])" "$ROOT/hooks.json")
out=$(cd "$ROOT" && printf '{"hookEventName":"SessionStart"}' | WIKI_ROOT="$(mktemp -d)/none" $cmd 2>/dev/null)
assert_contains "the literal hooks.json command runs from the plugin root" "injectSteps" "$out"

finish
