#!/usr/bin/env bash
# The extension seam (hooks/ext.py, api 1): core runs no add-on; an enabled extension runs at
# four phases, in core's order; anything wrong with one fails closed in the gate; and with
# nothing enabled, no extension process starts anywhere (the additive-only rule).
# Fixture: tests/fixtures/ext-demo (demo_enable in tests/lib.sh).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- boundary: core ships no add-on ---"
assert "the repository holds one plugin" "compendium" "$(ls "$ROOT/plugins")"
assert "the marketplace lists only core" "./plugins/compendium" \
  "$(python3 -c 'import json,sys; print(" ".join(p["source"] for p in json.load(open(sys.argv[1]))["plugins"]))' "$ROOT/.claude-plugin/marketplace.json")"
assert "core ships no git post-commit hook" "no" "$([ -e "$H/post-commit" ] && echo yes || echo no)"
assert "the only built-in extension is signals" "signals" "$(ls "$H/ext")"

XW="$(mktemp -d)/wiki"
mkdir -p "$XW"/{notes,hooks,bin}
cp -r "$H"/* "$XW/hooks/"; cp "$CORE"/bin/* "$XW/bin/"
chmod +x "$XW"/hooks/*.sh "$XW"/hooks/*.py "$XW/hooks/pre-commit" 2>/dev/null
printf -- '---\ntype: index\ntitle: K\n---\n[n](notes/n.md)\n' > "$XW/KNOWLEDGE.md"
printf -- '---\ntype: notes\ntitle: N\n---\nx [k](../KNOWLEDGE.md)\n' > "$XW/notes/n.md"
printf '{}\n' > "$XW/wiki.config.json"
git -C "$XW" init -q; git -C "$XW" config user.name t; git -C "$XW" config user.email t@t
git -C "$XW" config core.hooksPath hooks
# the fixture's pages carry a small backlog (no review dates): record it with --baseline and keep
# that config as the "no extensions" config the later steps restore
git -C "$XW" add -A; python3 "$H/lint.py" --baseline "$XW" >/dev/null; git -C "$XW" add -A
# DEMO.md is the extension's generated file (no frontmatter, exact text asserted): not a page
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['corpus_exclude']=['sources/','commands/','skills/','hooks/','DEMO.md']; json.dump(c, open(p,'w'), indent=2)" "$XW/wiki.config.json"
git -C "$XW" add -A
BASECFG="$(cat "$XW/wiki.config.json")"
git -C "$XW" commit -qm init --no-verify
export DEMO_TRACE="$(dirname "$XW")/trace"
PAYLOAD='{"hook_event_name":"Stop","stop_hook_active":false,"transcript_path":""}'
stop_hook() { printf '%s' "$PAYLOAD" | env -u CLAUDECODE CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$XW" bash "$H/auto-commit.sh"; }
start_hook() { printf '{}' | CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$XW" bash "$H/session-status.sh"; }
sub() { (cd "${2:-$XW}" 2>/dev/null || cd /; printf '{"hook_event_name":"SubagentStart","agent_type":"Explore","cwd":"%s"}' "${2:-$XW}" \
  | CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$1" bash "$H/subagent-context.sh" 2>/dev/null); }

echo "--- nothing enabled: no extension process starts ---"
# Tripwire: the fixture's files are present but not listed, so any run of them is a leak.
mkdir -p "$XW/.wiki/ext/demo"; cp "$ROOT/tests/fixtures/ext-demo/"* "$XW/.wiki/ext/demo/"
: > "$DEMO_TRACE"
printf '\nedit one\n' >> "$XW/notes/n.md"
git -C "$XW" add -A; git -C "$XW" commit -qm "plain commit" >/dev/null 2>&1
start_hook >/dev/null 2>&1
printf '\nedit two\n' >> "$XW/notes/n.md"; stop_hook >/dev/null 2>&1
bash "$H/lint.sh" "$XW" >/dev/null 2>&1
assert "an unlisted extension never runs (commit, session start, Stop, lint)" "" "$(cat "$DEMO_TRACE")"
assert "ext.py lists nothing" "" "$(python3 "$H/ext.py" list "$XW")"
# In-process: every phase returns at once without starting a process or calling git.
out=$(python3 - "$H" "$XW" <<'PY'
import io, subprocess, sys
sys.path.insert(0, sys.argv[1])
import ext
def boom(*a, **k):
    raise AssertionError("process started")
subprocess.run = subprocess.Popen = boom
sys.stdin = io.StringIO("{}")
print([ext.run_phase(p, sys.argv[2]) for p in ext.PHASES], ext.gate_codes(sys.argv[2]))
PY
)
assert "every phase is a no-op in-process: no spawn, no git" "[0, 0, 0, 0, 0] []" "$out"
assert "a subagent gets nothing" "" "$(sub "$XW")"
printf '{"signals": {"dir": "signals/"}}\n' > "$XW/wiki.config.json"
assert_contains "a built-in runs only once its config key is set" "signals" "$(python3 "$H/ext.py" list "$XW")"
printf '%s\n' "$BASECFG" > "$XW/wiki.config.json"
git -C "$XW" add -A; git -C "$XW" commit -qm "back to plain" --no-verify

echo "--- enabled: each phase runs at its point in core's order ---"
demo_enable "$XW"
git -C "$XW" add -A; git -C "$XW" commit -qm "enable demo" >/dev/null 2>&1
assert_contains "a listed wiki-resident extension is discovered" "demo	1	" "$(python3 "$H/ext.py" list "$XW")"
assert "its gate codes join the gate" "DEMO-FAIL" "$(python3 "$H/ext.py" gate-codes "$XW")"
assert "the commit ran generate before the check" "generate check" "$(tr '\n' ' ' < "$DEMO_TRACE" | sed 's/ $//')"
assert "and committed the generated file" "demo pages: 0" "$(git -C "$XW" show HEAD:DEMO.md)"
: > "$DEMO_TRACE"
ctx=$(start_hook 2>/dev/null)
assert_contains "session start carries its context" "demo: 0 page(s)" "$ctx"
out=$(sub "$XW")
assert_contains "a subagent gets the extensions' subagent context" '"hookEventName": "SubagentStart"' "$out"
assert_contains "with the payload and the session's repository" "demo subagent Explore in $(basename "$XW")" "$out"
assert_contains "under the wiki root" "(wiki root: $XW)" "$out"
assert "no wiki at the root: the subagent gets nothing" "" "$(sub "$XW/nowhere")"
printf '\nedit three\n' >> "$XW/notes/n.md"
out=$(stop_hook 2>/dev/null)
assert_contains "Stop carries its context, with the payload" "demo stop Stop" "$out"
assert "Stop committed the edit" "" "$(git -C "$XW" status --porcelain -- notes)"
touch "$XW/DEMO-BLOCK"
out=$(printf '%s' "$PAYLOAD" | python3 "$H/ext.py" run stop "$XW")
assert_contains "a stop step can block" '"block": "demo block"' "$out"
rm -f "$XW/DEMO-BLOCK"

echo "--- the gate: an extension's failures refuse the commit; anything wrong fails closed ---"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a clean extension check passes the lint" "0" "$rc"
assert_contains "and its counter joins the summary" "pages:0" "$out"
printf '\ndemo-bad\n' >> "$XW/notes/n.md"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "extension gate failures fail the lint" "1" "$rc"
assert_contains "with the extension's lines" "DEMO-FAIL notes/n.md contains demo-bad" "$out"
assert_contains "and its fail message" "FAIL (demo gate failures" "$out"
assert_contains "gate-only output names them too" "DEMO-FAIL notes/n.md" "$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$XW" 2>&1)"
git -C "$XW" add -A; git -C "$XW" commit -qm "bad" >/dev/null 2>&1; rc=$?
assert "the commit gate refuses it" "1" "$rc"
git -C "$XW" reset -q
# A page failing the check but left unstaged (held back) must not refuse someone else's commit:
# the check judges the staged view, per the ext.py contract.
printf -- '---\ntype: notes\ntitle: O\nstale_after: "2999-01-01"\nsources: ../KNOWLEDGE.md\n---\nother [k](../KNOWLEDGE.md)\n' > "$XW/notes/o.md"
printf '[o](notes/o.md)\n' >> "$XW/KNOWLEDGE.md"
git -C "$XW" add notes/o.md KNOWLEDGE.md; git -C "$XW" commit -qm "other" >/dev/null 2>&1; rc=$?
assert "a held-back failing page on disk does not refuse an unrelated commit" "0" "$rc"
git -C "$XW" checkout -q -- notes/n.md 2>/dev/null; git -C "$XW" reset -q
M="$XW/.wiki/ext/demo/ext.json"
cp "$M" "$M.good"
setrun() { python3 - "$M" "$1" "$2" <<'PY'
import json, sys
p, key, val = sys.argv[1], sys.argv[2], sys.argv[3]
m = json.load(open(p))
if key == "api":
    m["api"] = json.loads(val)
else:
    m["phases"]["check"][0]["run"] = val
json.dump(m, open(p, "w"))
PY
}
printf 'import sys; sys.exit(3)\n' > "$XW/.wiki/ext/demo/crash.py"
setrun run crash.py
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a check that ends without its summary line fails closed" "2" "$rc"
assert_contains "and says so" "EXT-CRASH demo" "$out"
assert_contains "and names the way out" "remove \"demo\" from \"extensions\" in wiki.config.json" "$out"
cp "$M.good" "$M"; setrun run nowhere.py
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a missing check script fails closed" "2" "$rc"
assert_contains "naming it" "EXT-MISSING demo" "$out"
assert_contains "and the way out" "remove \"demo\" from \"extensions\"" "$out"

echo "--- time limits: a hung step (and its grandchild) is stopped ---"
cp "$M.good" "$M"
t0=$(date +%s)
out=$(DEMO_HANG=check WIKI_EXT_TIMEOUT=1 bash "$H/lint.sh" "$XW" 2>&1); rc=$?
t1=$(date +%s)
assert "a check past its limit fails closed" "2" "$rc"
assert_contains "with EXT-TIMEOUT" "EXT-TIMEOUT demo: check step 1 ran past 1s" "$out"
assert "and the gate does not wait for the hung tree (< 15 s)" "yes" "$([ $((t1 - t0)) -lt 15 ] && echo yes || echo no)"
t0=$(date +%s)
out=$(printf '{"hook_event_name":"Stop"}' | DEMO_HANG=stop WIKI_EXT_TIMEOUT=1 python3 "$H/ext.py" run stop "$XW" 2>&1); rc=$?
t1=$(date +%s)
assert "a stop step past its limit does not fail the hook" "0" "$rc"
assert_contains "it is dropped with a warning" "EXT-TIMEOUT demo: stop step 1" "$out"
assert "promptly (< 15 s)" "yes" "$([ $((t1 - t0)) -lt 15 ] && echo yes || echo no)"
out=$(DEMO_HANG=generate WIKI_EXT_TIMEOUT=1 python3 "$H/ext.py" run pre-commit-generate "$XW" 2>&1); rc=$?
assert "a generate step past its limit is skipped" "0" "$rc"
assert_contains "with a warning" "EXT-TIMEOUT demo: pre-commit-generate step 1" "$out"
python3 - "$H" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import ext
assert ext.LIMITS == {"pre-commit-generate": 10, "check": 10, "session-context": 2,
                      "subagent-context": 2, "stop": 2}, ext.LIMITS
PY
assert "the default limits are 10 s in the gate, 2 s per turn" "0" "$?"
for api in 2 '"1"' true; do
  cp "$M.good" "$M"; setrun api "$api"
  out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
  assert "api $api fails closed" "2" "$rc"
done
assert_contains "with EXT-API and the fix" "remove \"demo\" from \"extensions\"" "$out"
rm -rf "$XW/.wiki/ext/demo"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a listed extension whose files are gone fails closed" "2" "$rc"
assert_contains "with EXT-MISSING" "EXT-MISSING demo" "$out"
assert_contains "and session start says so instead of failing" "EXT-MISSING demo" "$(start_hook 2>/dev/null)"
printf '%s\n' "$BASECFG" > "$XW/wiki.config.json"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "unlisting the extension is the way out" "0" "$rc"
rm -rf "$(dirname "$XW")"

finish
