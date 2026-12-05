#!/usr/bin/env bash
# Hook context budget: SessionStart and SubagentStart hold additionalContext and systemMessage to
# context_max_chars (default 9000, clamped to 10000) by dropping whole blocks from the lowest
# priority up; session-status.py --measure lists the blocks. Also the subagent-context phase's
# total deadline and a relative wiki root on SubagentStart.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

T="$(mktemp -d)"; BW="$T/wiki"
mkdir -p "$BW/notes" "$BW/status.d" "$BW/.wiki/ext/big"
printf -- '---\ntype: index\ntitle: K\n---\n[n](notes/n.md)\n' > "$BW/KNOWLEDGE.md"
printf -- '---\ntype: notes\ntitle: N\n---\nx [k](../KNOWLEDGE.md)\n' > "$BW/notes/n.md"
# Step scripts: print "STEP-<tag>" then BIG_<tag> chars of 80-char lines; sleep BIG_SLEEP seconds.
cat > "$BW/.wiki/ext/big/a.py" <<'EOF'
import os, sys, time
tag = sys.argv[1]
time.sleep(float(os.environ.get("BIG_SLEEP") or 0))
n = int(os.environ.get("BIG_" + tag) or 40)
body = "".join(("%s-%04d " % (tag, i)).ljust(79, ".") + "\n" for i in range(n // 80 + 1))[:n]
print(f"STEP-{tag}\n{body}".rstrip("\n"))
EOF
cp "$BW/.wiki/ext/big/a.py" "$BW/.wiki/ext/big/b.py"
cat > "$BW/.wiki/ext/big/ext.json" <<'EOF'
{"api": 1, "name": "big",
 "phases": {"session-context": [{"run": "a.py A"}, {"run": "b.py B"}],
            "subagent-context": [{"run": "a.py SA"}, {"run": "b.py SB"}]}}
EOF
for d in 1 2; do
  printf '#!/usr/bin/env bash\nprintf "DROPIN-%s\\n"; head -c "${DROP%s:-40}" /dev/zero | tr "\\0" d; echo\n' "$d" "$d" \
    > "$BW/status.d/$d-drop.sh"
done
setcfg() { printf '{"extensions": ["big"], "young_wiki_pages": 0%s}\n' "${1:-}" > "$BW/wiki.config.json"; }
setcfg
git -C "$BW" init -q; git -C "$BW" config user.name t; git -C "$BW" config user.email t@t
git -C "$BW" add -A; git -C "$BW" commit -qm init --no-verify
TR="$T/transcript.jsonl"; echo '{}' > "$TR"
start() { printf '%s' "${1:-{\}}" | CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$BW" \
  bash "$H/session-status.sh" 2>/dev/null; }
sub() { (cd "${2:-$BW}" && printf '{"hook_event_name":"SubagentStart","agent_type":"Explore","cwd":"%s"}' "$BW" \
  | CLAUDE_PLUGIN_OPTION_WIKI_ROOT="${1:-$BW}" bash "$H/subagent-context.sh" 2>/dev/null); }
field() { python3 -c 'import json,sys
d = json.loads(sys.stdin.read() or "{}")
v = d.get("systemMessage", "") if sys.argv[1] == "sys" else d.get("hookSpecificOutput", {}).get("additionalContext", "")
sys.stdout.write(v)' "$1"; }
len() { python3 -c 'import json,sys; d=json.loads(sys.stdin.read() or "{}"); print(len(d.get("hookSpecificOutput",{}).get("additionalContext","")))'; }
expect() { python3 - "$@" <<'PY'
import sys
def step(tag, n):
    body = "".join(("%s-%04d " % (tag, i)).ljust(79, ".") + "\n" for i in range(n // 80 + 1))[:n]
    return f"STEP-{tag}\n{body}".rstrip("\n")
root, mode = sys.argv[1], sys.argv[2]
if mode == "session":
    parts = [step("A", 40), step("B", 40), "DROPIN-1\n" + "d" * 40, "DROPIN-2\n" + "d" * 40]
    sys.stdout.write(f"(wiki root: {root})\n\n" + "".join(p + "\n\n" for p in parts))
else:
    sys.stdout.write(f"(wiki root: {root})\n\n{step('SA', 40)}\n\n{step('SB', 40)}")
PY
}

echo "--- under the cap: output is the plain concatenation, no warning ---"
out=$(start)
assert "(e) session context is byte-identical to the unbudgeted form" "$(expect "$BW" session)" "$(printf '%s' "$out" | field ctx)"
assert "and no budget warning" "0" "$(printf '%s' "$out" | field sys | grep -c 'over budget')"
assert "and no extension warning" "0" "$(printf '%s' "$out" | field sys | grep -c 'EXT-')"
out=$(sub)
assert "(e) subagent context is byte-identical to the unbudgeted form" "$(expect "$BW" sub)" "$(printf '%s' "$out" | field ctx)"
assert "and it has no systemMessage" "" "$(printf '%s' "$out" | field sys)"
python3 "$H/session-status.py" --measure "$BW" >/dev/null 2>&1; rc=$?
assert "(f) --measure exits 0 under the cap" "0" "$rc"

echo "--- over the cap: drop-ins go first, whole ---"
PAY="{\"hook_event_name\":\"SessionStart\",\"source\":\"compact\",\"transcript_path\":\"$TR\"}"
out=$(BIG_B=4000 DROP1=3000 DROP2=3000 start "$PAY")
ctx=$(printf '%s' "$out" | field ctx)
assert "(a) context is within the cap" "yes" "$([ "$(printf '%s' "$out" | len)" -le 9000 ] && echo yes || echo no)"
assert_contains "(b) the wiki root line is intact" "(wiki root: $BW)" "$ctx"
assert_contains "(b) the compaction note is intact" "Context was just compacted or cleared" "$ctx"
assert_contains "(b) extension step b.py is intact" "B-0049 " "$ctx"
assert_contains "the first drop-in is kept" "DROPIN-1" "$ctx"
assert "the last drop-in is dropped whole" "0" "$(printf '%s' "$ctx" | grep -c 'DROPIN-2')"
assert_contains "(c) and named with its path" "(context over budget: dropped status.d drop-in 2-drop.sh; see: $BW/status.d/2-drop.sh)" "$ctx"
assert_contains "(d) systemMessage warns" "session context over budget: " "$(printf '%s' "$out" | field sys)"
assert_contains "(d) naming what was dropped" "of 9000 chars; dropped: status.d drop-in 2-drop.sh" "$(printf '%s' "$out" | field sys)"
mout=$(BIG_B=4000 DROP1=3000 DROP2=3000 python3 "$H/session-status.py" --measure "$BW" 2>&1); rc=$?
assert "(f) --measure exits 1 when a block is dropped" "1" "$rc"
assert_contains "(f) one line per block" "dropped  status.d drop-in 2-drop.sh" "$mout"
assert_contains "(f) and the total against the cap" "of 9000 chars" "$mout"

echo "--- an extension step is dropped with its command ---"
out=$(BIG_B=8500 start "$PAY")
ctx=$(printf '%s' "$out" | field ctx)
assert "(a) within the cap" "yes" "$([ "$(printf '%s' "$out" | len)" -le 9000 ] && echo yes || echo no)"
assert_contains "(b) step a.py is intact" "STEP-A" "$ctx"
assert "step b.py is gone" "0" "$(printf '%s' "$ctx" | grep -c 'STEP-B')"
assert_contains "(c) named with the command that produced it" "dropped extension step b.py; see: " "$ctx"
assert_contains "(c) the command runs its script" "big/b.py B" "$ctx"

echo "--- a block alone over the cap is cut at a line boundary ---"
out=$(BIG_B=12000 start "$PAY")
ctx=$(printf '%s' "$out" | field ctx)
assert "(a) within the cap" "yes" "$([ "$(printf '%s' "$out" | len)" -le 9000 ] && echo yes || echo no)"
assert_contains "the cut step keeps its head" "STEP-B" "$ctx"
assert_contains "named as cut" "(context over budget: cut extension step b.py" "$ctx"
assert "no partial line is left" "0" "$(printf '%s\n' "$ctx" | grep -E '^B-[0-9]{4} ' | grep -vcE '^B-[0-9]{4} \.+$')"
assert_contains "the warning names it" "extension step b.py (cut)" "$(printf '%s' "$out" | field sys)"

echo "--- the cap: configurable, clamped to 10000 ---"
setcfg ', "context_max_chars": 3000'
out=$(BIG_B=4000 start)
assert "a smaller cap is honoured" "yes" "$([ "$(printf '%s' "$out" | len)" -le 3000 ] && echo yes || echo no)"
setcfg ', "context_max_chars": 50000'
out=$(BIG_B=20000 start)
assert "a cap over 10000 is clamped" "yes" "$([ "$(printf '%s' "$out" | len)" -le 10000 ] && echo yes || echo no)"
assert_contains "with a warning" "context_max_chars 50000 is over the harness limit 10000" "$(printf '%s' "$out" | field sys)"
setcfg

echo "--- (g) SubagentStart is capped too ---"
out=$(BIG_SB=12000 sub)
assert "within the cap" "yes" "$([ "$(printf '%s' "$out" | len)" -le 9000 ] && echo yes || echo no)"
assert_contains "the root line is intact" "(wiki root: $BW)" "$(printf '%s' "$out" | field ctx)"
assert_contains "the first step is intact" "STEP-SA" "$(printf '%s' "$out" | field ctx)"
assert_contains "the oversized step is named" "extension step b.py" "$(printf '%s' "$out" | field ctx)"
assert_contains "and the systemMessage warns" "subagent context over budget" "$(printf '%s' "$out" | field sys)"

echo "--- SubagentStart: a relative wiki root resolves once ---"
out=$(sub wiki "$T")
assert_contains "the extension's context arrives" "STEP-SA" "$(printf '%s' "$out" | field ctx)"
assert_contains "under the absolute root" "(wiki root: $(cd "$T" && pwd -P)/wiki)" "$(printf '%s' "$out" | field ctx)"

echo "--- subagent-context: all steps share one deadline ---"
python3 - "$H" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import ext
assert ext.DEADLINES == {"subagent-context": 5}, ext.DEADLINES
PY
assert "the default phase deadline is 5 s" "0" "$?"
t0=$(date +%s)
out=$(printf '{}' | BIG_SLEEP=1.5 WIKI_EXT_DEADLINE=1 python3 "$H/ext.py" run subagent-context "$BW" 2>&1)
t1=$(date +%s)
assert_contains "a step past the phase deadline is skipped" "EXT-DEADLINE big: subagent-context step 2 skipped" "$out"
assert "promptly (< 5 s)" "yes" "$([ $((t1 - t0)) -lt 5 ] && echo yes || echo no)"
out=$(printf '{}' | python3 "$H/ext.py" run session-context "$BW")
assert_contains "ext.py returns each step's context (api 1 keys kept)" '"context": "STEP-A' "$out"
assert_contains "under steps, by script name" '"name": "b.py"' "$out"

rm -rf "$T"
finish
