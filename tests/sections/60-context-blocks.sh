#!/usr/bin/env bash
# Session-context ceilings declared per provider (context_blocks in wiki.config.json), checked at
# the commit gate from the staged snapshot without running any provider. Strict only when a wiki
# sets context_blocks: a wiki that has not opted in commits and starts sessions as before.
# Provider IDs: ext:<extension>:<step id> for a session-context step, status.d/<file> for a
# drop-in. At session start a strict wiki leaves out a provider with no ceiling, with one note.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

T="$(mktemp -d)"; LW="$T/wiki"; MARK="$T/marks"; mkdir -p "$MARK"
python3 "$CORE/bin/wiki-scaffold" "$LW" >/dev/null 2>&1
git -C "$LW" init -q; git -C "$LW" config user.name t; git -C "$LW" config user.email t@t
git -C "$LW" config core.hooksPath hooks
mkdir -p "$LW/.wiki/ext/blk" "$LW/status.d"
# A provider writes a marker when run, so a test can prove the gate never ran it.
cat > "$LW/.wiki/ext/blk/p.py" <<EOF
import sys
open("$MARK/" + sys.argv[1], "w").close()
if sys.argv[1] != "quiet":
    print("PROVIDER-" + sys.argv[1])
# BIG_<arg> chars more, as 80-char numbered lines, so a test can see where a cut fell.
import os
n = int(os.environ.get("BIG_" + sys.argv[1]) or 0)
if n:
    print("".join(("%s-%04d " % (sys.argv[1], i)).ljust(79, ".") + "\n" for i in range(n // 80 + 1))[:n].rstrip("\n"))
EOF
printf '#!/usr/bin/env bash\ntouch "%s/drop-$(basename "$0")"\necho "DROPIN-$(basename "$0")"\n' "$MARK" \
  > "$LW/status.d/10-a.sh"
manifest() { # manifest <steps json>
  printf '{"api": 1, "name": "blk", "phases": {"session-context": %s}}\n' "$1" > "$LW/.wiki/ext/blk/ext.json"; }
manifest '[{"run": "p.py one"}, {"run": "p.py two"}]'
setcfg() { # setcfg [<extra json members>]: rewrite wiki.config.json with blk enabled
  python3 - "$LW/wiki.config.json" "${1:-}" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
for k in ("context_blocks", "context_max_chars"):
    c.pop(k, None)
c["extensions"] = ["blk"]
if sys.argv[2]:
    c.update(json.loads("{" + sys.argv[2] + "}"))
json.dump(c, open(p, "w"), indent=2)
PY
}
setcfg
git -C "$LW" add -A; git -C "$LW" commit -qm init >/dev/null 2>&1
assert "the fixture commits through the gate" "" "$(git -C "$LW" status --porcelain)"
RES=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib; print(wikilib.CONTEXT_CORE_RESERVE)" 2>/dev/null)
assert "core declares a fixed reserve for its own text" "yes" "$([ -n "$RES" ] && [ "$RES" -gt 0 ] 2>/dev/null && echo yes || echo no)"

n=0
probe() { # probe: commit a one-line page edit with whatever else is staged; prints the gate output, returns its rc
  n=$((n + 1)); printf 'probe %s\n' "$n" >> "$LW/KNOWLEDGE.md"
  git -C "$LW" add KNOWLEDGE.md wiki.config.json
  git -C "$LW" commit -qm "probe $n" 2>&1; }
clean() { git -C "$LW" reset -q --hard HEAD; rm -f "$MARK"/*; }
start() { printf '{"hook_event_name":"SessionStart","source":"startup"}' \
  | CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null; }
field() { python3 -c 'import json,sys
d = json.loads(sys.stdin.read() or "{}")
v = d.get("systemMessage", "") if sys.argv[1] == "sys" else d.get("hookSpecificOutput", {}).get("additionalContext", "")
sys.stdout.write(v)' "$1"; }

echo "--- not opted in: commits and session start are unchanged ---"
out=$(probe); rc=$?
assert "an ID-less step and an unallocated drop-in commit as before" "0" "$rc"
ctx=$(start | field ctx)
assert_contains "the ID-less step still reaches the session" "PROVIDER-one" "$ctx"
assert_contains "and so does the drop-in" "DROPIN-10-a.sh" "$ctx"

echo "--- opting in with null or an empty map ---"
setcfg '"context_blocks": null'
out=$(probe); rc=$?
assert "context_blocks: null is refused" "1" "$rc"
assert_contains "naming the key" "CONTEXT-BLOCKS context_blocks must be" "$out"
clean
setcfg '"context_blocks": {}'
out=$(probe); rc=$?
assert "an empty map exposes the missing declarations" "1" "$rc"
assert_contains "a step without an id is named by its manifest step" "CONTEXT-BLOCKS ext:blk: session-context step 1 has no id" "$out"
assert_contains "naming the manifest" ".wiki/ext/blk/ext.json" "$out"
assert_contains "a tracked drop-in without a ceiling is named by its path" "CONTEXT-BLOCKS status.d/10-a.sh has no ceiling" "$out"
assert "no provider ran at the gate" "" "$(ls "$MARK")"
clean

echo "--- a complete declaration commits ---"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000}'
git -C "$LW" add .wiki/ext/blk/ext.json
out=$(probe); rc=$?
assert "every provider declared, sum within the cap: commits" "0" "$rc"
assert "and no provider ran at the gate" "" "$(ls "$MARK")"
ctx=$(start | field ctx)
assert_contains "a declared step reaches the session" "PROVIDER-one" "$ctx"
assert_contains "a declared drop-in reaches the session" "DROPIN-10-a.sh" "$ctx"
rm -f "$MARK"/*

echo "--- refused declarations ---"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "one", "run": "p.py two"}]'
git -C "$LW" add .wiki/ext/blk/ext.json
out=$(probe); rc=$?
assert "two steps with one id are refused" "1" "$rc"
assert_contains "naming the id and both steps" "CONTEXT-BLOCKS ext:blk:one: session-context steps 1 and 2 share one id" "$out"
clean
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}, {"id": "two", "run": "p.py two"}]'
git -C "$LW" add .wiki/ext/blk/ext.json
out=$(probe); rc=$?
assert "a valid step with no ceiling is refused" "1" "$rc"
assert_contains "naming its provider ID" "CONTEXT-BLOCKS ext:blk:two has no ceiling" "$out"
clean
manifest '[{"id": "one two", "run": "p.py one"}]'
git -C "$LW" add .wiki/ext/blk/ext.json
out=$(probe); rc=$?
assert "an id with a space is refused" "1" "$rc"
assert_contains "naming it" "CONTEXT-BLOCKS ext:blk: session-context step 1 id 'one two'" "$out"
clean
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000, "status.d/gone.sh": 50}'
out=$(probe); rc=$?
assert "a ceiling for no provider is refused" "1" "$rc"
assert_contains "naming it" "CONTEXT-BLOCKS status.d/gone.sh names no provider" "$out"
clean
setcfg '"context_blocks": {"ext:blk:one": 0, "ext:blk:quiet": "100", "status.d/10-a.sh": 1000}'
out=$(probe); rc=$?
assert "a ceiling that is not a positive whole number is refused" "1" "$rc"
assert_contains "zero" "CONTEXT-BLOCKS ext:blk:one ceiling must be a positive whole number, got 0" "$out"
assert_contains "a string" "CONTEXT-BLOCKS ext:blk:quiet ceiling must be a positive whole number, got '100'" "$out"
clean

echo "--- the ceilings and the core reserve fit the effective cap ---"
over=$((9000 - RES - 1000 - 100 + 1))
setcfg "\"context_blocks\": {\"ext:blk:one\": $over, \"ext:blk:quiet\": 100, \"status.d/10-a.sh\": 1000}"
out=$(probe); rc=$?
assert "one character over is refused" "1" "$rc"
assert_contains "showing the sum, the reserve and the cap" "CONTEXT-BLOCKS ceilings sum to $((over + 1100)) chars; with the core reserve of $RES that is over the cap of 9000" "$out"
clean
setcfg "\"context_blocks\": {\"ext:blk:one\": $((over - 1)), \"ext:blk:quiet\": 100, \"status.d/10-a.sh\": 1000}"
out=$(probe); rc=$?
assert "exact equality commits" "0" "$rc"
over=$((10000 - RES - 1100 + 1))
setcfg "\"context_max_chars\": 50000, \"context_blocks\": {\"ext:blk:one\": $over, \"ext:blk:quiet\": 100, \"status.d/10-a.sh\": 1000}"
out=$(probe); rc=$?
assert "a cap over the harness limit is judged at 10000" "1" "$rc"
assert_contains "and says so" "over the cap of 10000" "$out"
clean
setcfg "\"context_max_chars\": 50000, \"context_blocks\": {\"ext:blk:one\": $((over - 1)), \"ext:blk:quiet\": 100, \"status.d/10-a.sh\": 1000}"
out=$(probe); rc=$?
assert "and fits at exactly 10000" "0" "$rc"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000}'
out=$(probe); rc=$?
assert "back to the plain declaration" "0" "$rc"

echo "--- the gate judges the staged snapshot ---"
manifest '[{"run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'
git -C "$LW" add .wiki/ext/blk/ext.json
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'
printf '#!/usr/bin/env bash\ntouch "%s/drop-local"\necho DROPIN-LOCAL\n' "$MARK" > "$LW/status.d/90-local.sh"
out=$(probe); rc=$?
assert "a staged step without an id is refused though the working tree is valid" "1" "$rc"
assert_contains "naming the staged step" "ext:blk: session-context step 1 has no id" "$out"
assert "no provider ran" "" "$(ls "$MARK")"
assert "the untracked drop-in is not part of the verdict" "0" "$(printf '%s' "$out" | grep -c '90-local')"
git -C "$LW" reset -q KNOWLEDGE.md wiki.config.json; git -C "$LW" checkout -q -- KNOWLEDGE.md
git -C "$LW" add .wiki/ext/blk/ext.json            # the valid copy staged
manifest '[{"run": "p.py one"}]'                     # a broken one left on disk
out=$(probe); rc=$?
assert "a valid staged manifest commits though the working tree is broken" "0" "$rc"
assert "still without running a provider" "" "$(ls "$MARK")"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'

echo "--- strict session start leaves out a provider with no ceiling ---"
out=$(start); ctx=$(printf '%s' "$out" | field ctx); msg=$(printf '%s' "$out" | field sys)
assert_contains "declared providers are shown" "PROVIDER-one" "$ctx"
assert "the unallocated local drop-in is not shown" "0" "$(printf '%s' "$ctx" | grep -c 'DROPIN-LOCAL')"
assert "and not run" "no" "$([ -e "$MARK/drop-local" ] && echo yes || echo no)"
assert_contains "the owner is told in one line" "status.d/90-local.sh has no ceiling in context_blocks; not shown" "$msg"
rm -f "$LW/status.d/90-local.sh" "$MARK"/*
manifest '[{"id": "one", "run": "p.py one"}, {"run": "p.py two"}]'
out=$(start); ctx=$(printf '%s' "$out" | field ctx); msg=$(printf '%s' "$out" | field sys)
assert "a local step without an id is not shown" "0" "$(printf '%s' "$ctx" | grep -c 'PROVIDER-two')"
assert_contains "and named" "ext:blk: session-context step 2 has no id; not shown" "$msg"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'

echo "--- review: a staged manifest that cannot load is refused ---"
printf '%s\n' '{"api": 2, "name": "blk", "phases": {"session-context": [{"run": "p.py one"}]}}' > "$LW/.wiki/ext/blk/ext.json"
git -C "$LW" add .wiki/ext/blk/ext.json
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'
out=$(probe); rc=$?
assert "a staged manifest on an unsupported api is refused though the disk copy is valid" "1" "$rc"
assert_contains "named under CONTEXT-BLOCKS" "CONTEXT-BLOCKS EXT-API blk" "$out"
clean
printf '{"api": 1, "name": "blk", "phases": {"session-context": {"id": "one", "run": "p.py one"}}}\n' > "$LW/.wiki/ext/blk/ext.json"
git -C "$LW" add .wiki/ext/blk/ext.json
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'
out=$(probe); rc=$?
assert "a session-context phase that is not a list is refused" "1" "$rc"
assert_contains "naming it" "CONTEXT-BLOCKS ext:blk: session-context must be a list of steps" "$out"
clean

printf '{"api": 1, "name": "blk", "phases": null}\n' > "$LW/.wiki/ext/blk/ext.json"
git -C "$LW" add .wiki/ext/blk/ext.json
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'
out=$(probe); rc=$?
assert "a staged manifest whose phases is not an object is refused" "1" "$rc"
assert_contains "naming it" "CONTEXT-BLOCKS ext:blk: phases must be an object" "$out"
clean
setcfg '"signals": {"dir": "signals"}, "context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000}'
mkdir -p "$LW/.wiki/ext/signals"; echo '[]' > "$LW/.wiki/ext/signals/ext.json"
git -C "$LW" add .wiki/ext/signals/ext.json
out=$(probe); rc=$?
assert "a staged built-in override that is not an object is refused" "1" "$rc"
assert_contains "naming it" "CONTEXT-BLOCKS EXT-MISSING signals" "$out"
git -C "$LW" rm -q --cached .wiki/ext/signals/ext.json; rm -rf "$LW/.wiki/ext/signals"; clean

echo "--- review: a staged config that cannot be read fails closed ---"
setcfg '"context_blocks": {}'
git -C "$LW" add wiki.config.json
git -C "$LW" update-index --cacheinfo "100644,$(printf '%040d' 1),wiki.config.json"
out=$(cd "$LW" && WIKI_CHECK_INDEX=1 bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a config entry whose blob is missing fails closed" "2" "$rc"
assert_contains "and says so" "context_blocks check could not run" "$out"
git -C "$LW" add wiki.config.json; clean

mkdir -p "$T/shim"; REALGIT=$(python3 -c 'import shutil; print(shutil.which("git"))')
cat > "$T/shim/git" <<EOF
#!$(python3 -c 'import sys; print(sys.executable)')
import subprocess, sys
if sys.argv[1:] == ["show", ":wiki.config.json"]:
    sys.exit(128)
sys.exit(subprocess.call([r"$REALGIT"] + sys.argv[1:]))
EOF
exe_stub "$T/shim/git"
setcfg '"context_blocks": {"ext:blk:one": 0, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000}'
git -C "$LW" add wiki.config.json
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000}'
out=$(cd "$LW" && PATH="$(pathdir "$T/shim"):$PATH" WIKI_CHECK_INDEX=1 bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a staged config git cannot show fails closed, never read from disk" "2" "$rc"
clean

echo "--- review: a directory named wiki.config.json is not a config ---"
T2="$T/noconf"; mkdir -p "$T2/wiki.config.json"; echo x > "$T2/wiki.config.json/readme.txt"
git -C "$T2" init -q; git -C "$T2" add -A
out=$(cd "$T2" && WIKI_CHECK_INDEX=1 python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib; print(wikilib.context_block_problems('$T2'))" 2>&1)
assert "it opts nothing in" "[]" "$out"

echo "--- review: a directory named like a drop-in needs no ceiling ---"
mkdir -p "$LW/status.d/folder.sh"; echo x > "$LW/status.d/folder.sh/nested.txt"
git -C "$LW" add status.d/folder.sh/nested.txt
out=$(probe); rc=$?
assert "status.d/folder.sh/ is not a provider" "0" "$rc"

echo "--- review: strict session start checks declarations before running a step ---"
manifest '[{"id": "bad", "run": "p.py '"'"'x"}, {"id": "q2", "run": "p.py quiet"}, {"id": "one", "run": "p.py one"}]'
out=$(start); ctx=$(printf '%s' "$out" | field ctx); msg=$(printf '%s' "$out" | field sys)
assert_contains "an allocated step still shows after a broken unallocated one" "PROVIDER-one" "$ctx"
assert_contains "the broken unallocated step is named" "ext:blk:bad has no ceiling in context_blocks; not shown" "$msg"
assert_contains "a quiet unallocated step is named" "ext:blk:q2 has no ceiling in context_blocks; not shown" "$msg"
assert "and was not run" "no" "$([ -e "$MARK/quiet" ] && echo yes || echo no)"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}]'; rm -f "$MARK"/*

echo "--- review: a failed inventory fails closed ---"
# A Python forwarder (exe_stub makes it launchable by native Windows Python too).
cat > "$T/shim/git" <<EOF
#!$(python3 -c 'import sys; print(sys.executable)')
import subprocess, sys
if any("status.d" in a for a in sys.argv[1:]):
    sys.exit(128)
sys.exit(subprocess.call([r"$REALGIT"] + sys.argv[1:]))
EOF
exe_stub "$T/shim/git"
out=$(cd "$LW" && PATH="$(pathdir "$T/shim"):$PATH" WIKI_CHECK_INDEX=1 bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "git failing to list the drop-ins fails closed" "2" "$rc"
assert_contains "and says so" "context_blocks check could not run" "$out"

echo "--- review: a config absent from the commit does not opt it in ---"
setcfg '"context_blocks": null'
printf 'probe x\n' >> "$LW/KNOWLEDGE.md"; git -C "$LW" add KNOWLEDGE.md; git -C "$LW" rm -q --cached wiki.config.json
out=$(cd "$LW" && WIKI_CHECK_INDEX=1 bash "$LW/hooks/lint.sh" "$LW" 2>&1)
assert "the untracked config's context_blocks is not judged" "0" "$(printf '%s' "$out" | grep -c 'CONTEXT-BLOCKS')"
git -C "$LW" add wiki.config.json; clean

echo "--- review: the gate and session start list the same drop-ins ---"
printf '#!/usr/bin/env bash\necho DOT\n' > "$LW/status.d/.local.sh"
git -C "$LW" add -f status.d/.local.sh
out=$(probe); rc=$?
assert "a dot drop-in, which session start never runs, needs no ceiling" "0" "$rc"
printf '#!/usr/bin/env bash\necho NEW\n' > "$LW/status.d/new.sh"
git -C "$LW" add -N status.d/new.sh
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "status.d/10-a.sh": 1000, "status.d/new.sh": 100}'
out=$(probe); rc=$?
assert "an intent-to-add drop-in is not in the commit, so its ceiling names no provider" "1" "$rc"
assert_contains "naming it" "CONTEXT-BLOCKS status.d/new.sh names no provider" "$out"
git -C "$LW" rm -q --cached status.d/new.sh; rm -f "$LW/status.d/new.sh"; clean

echo "--- review: a malformed built-in override fails as before without opt-in ---"
setcfg '"signals": {"dir": "signals"}'
python3 - "$LW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["extensions"] = []
json.dump(c, open(p, "w"), indent=2)
PY
mkdir -p "$LW/.wiki/ext/signals"; echo '[]' > "$LW/.wiki/ext/signals/ext.json"
bash "$LW/hooks/lint.sh" "$LW" >/dev/null 2>&1; rc=$?
assert "a resident signals manifest that is not an object still fails lint closed" "2" "$rc"
rm -rf "$LW/.wiki/ext/signals"; clean

echo "=== step 2: core holds each provider to its ceiling ==="
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}, {"id": "two", "run": "p.py two"}]'
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'
git -C "$LW" add -A; git -C "$LW" commit -qm "step 2 fixture" >/dev/null 2>&1
assert "the step 2 fixture commits" "" "$(git -C "$LW" status --porcelain)"
blockof() { python3 -c 'import sys,re
ctx, tag = sys.stdin.read(), sys.argv[1]
parts = ctx.split("\n\n")
i = next(i for i, p in enumerate(parts) if p.startswith("PROVIDER-" + tag))
blk = parts[i] + "\n\n"
if i + 1 < len(parts) and parts[i + 1].startswith("(cut:"):
    blk += parts[i + 1] + "\n\n"
print(len(blk))' "$1"; }

echo "--- a provider over its ceiling is cut locally, with a pointer ---"
out=$(BIG_one=5000 start); ctx=$(printf '%s' "$out" | field ctx)
assert_contains "its head is kept" "PROVIDER-one" "$ctx"
assert_contains "a pointer says how much was cut" "(cut: " "$ctx"
assert_contains "and names the whole block's command" "--block ext:blk:one" "$ctx"
assert "the block with its pointer fits its ceiling" "yes" "$([ "$(printf '%s' "$ctx" | blockof one)" -le 2000 ] && echo yes || echo no)"
assert_contains "the other providers are whole" "DROPIN-10-a.sh" "$ctx"
assert "nothing is dropped by the total cap" "0" "$(printf '%s' "$ctx" | grep -c 'context over budget')"
assert "no partial line is left" "0" "$(printf '%s\n' "$ctx" | grep -E '^one-[0-9]{4} ' | grep -vcE '^one-[0-9]{4} \.+$')"
cmd=$(printf '%s\n' "$ctx" | sed -n 's/^(cut: [0-9]* more chars; the whole block: \(.*\))$/\1/p' | head -1)
full=$(cd "$T" && eval "BIG_one=5000 $cmd" 2>/dev/null)
assert_contains "the pointer, run from another directory, recovers the last row" "one-0062" "$full"

echo "--- the same script twice: each step held to its own ceiling ---"
out=$(BIG_one=1000 BIG_two=1500 start); ctx=$(printf '%s' "$out" | field ctx)
assert_contains "the larger allocation is whole" "one-0012" "$ctx"
assert_contains "the smaller one is cut" "--block ext:blk:two" "$ctx"
cmd=$(printf '%s\n' "$ctx" | sed -n 's/^(cut: [0-9]* more chars; the whole block: \(.*\))$/\1/p' | head -1)
full=$(cd "$T" && eval "BIG_one=1000 BIG_two=1500 $cmd" 2>/dev/null)
assert_contains "its pointer recovers its own variant" "two-0018" "$full"
assert "and not the other step's" "0" "$(printf '%s' "$full" | grep -c 'one-')"

echo "--- a ceiling too small for the pointer: the block goes to the owner line ---"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 30, "status.d/10-a.sh": 1000}'
out=$(BIG_two=1000 start); ctx=$(printf '%s' "$out" | field ctx); msg=$(printf '%s' "$out" | field sys)
assert "the block is not in the context" "0" "$(printf '%s' "$ctx" | grep -c 'PROVIDER-two')"
assert_contains "the owner is told where to see it" "ext:blk:two is over its ceiling of 30 chars; the whole block: " "$msg"
clean

echo "--- core text stays within its reserve: compaction and a failure log at the cap ---"
fill=$((9000 - RES - 100 - 700 - 1000))
setcfg "\"context_blocks\": {\"ext:blk:one\": $fill, \"ext:blk:quiet\": 100, \"ext:blk:two\": 700, \"status.d/10-a.sh\": 1000}"
mkdir -p "$T/deep/a/much/longer/nested/transcript/folder"; TRX="$T/deep/a/much/longer/nested/transcript/folder/session.jsonl"; echo '{}' > "$TRX"
python3 -c 'import sys; open(sys.argv[1], "w").write("".join("  FAIL line %03d of the gate output ........................................\n" % i for i in range(80)))' "$LW/.auto-commit-failed"
PAYC="{\"hook_event_name\":\"SessionStart\",\"source\":\"compact\",\"transcript_path\":\"$TRX\"}"
out=$(printf '%s' "$PAYC" | BIG_one=20000 BIG_two=1000 CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
ctx=$(printf '%s' "$out" | field ctx)
assert "the context is within the cap" "yes" "$([ "${#ctx}" -le 9000 ] && echo yes || echo no)"
assert_contains "the root line is there" "(wiki root: $LW)" "$ctx"
assert_contains "the recovery pointer is there" "user-turns.py" "$ctx"
assert_contains "the failure log is pointed to" "$LW/.auto-commit-failed" "$ctx"
assert_contains "the first failure line is shown" "FAIL line 000" "$ctx"
assert_contains "every provider is there: one" "PROVIDER-one" "$ctx"
assert_contains "two" "PROVIDER-two" "$ctx"
assert_contains "the drop-in" "DROPIN-10-a.sh" "$ctx"
assert "nothing is dropped by the total cap" "0" "$(printf '%s' "$ctx" | grep -c 'context over budget')"
rm -f "$LW/.auto-commit-failed"

echo "--- Antigravity: one channel, one budget ---"
out=$(printf '{"hookEventName":"SessionStart","conversationId":"c1"}' | CODEX_THREAD_ID= BIG_one=20000 BIG_two=1000 \
  CLAUDE_PLUGIN_ROOT="$CORE" WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
inj=$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["injectSteps"][0]["systemMessage"]["systemMessage"], end="")')
assert "the injected string, context and warnings together, fits the cap" "yes" "$([ "${#inj}" -le 9000 ] && echo yes || echo no)"
assert_contains "and still carries the context" "PROVIDER-one" "$inj"
clean

echo "=== step 2 review ==="
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'

echo "--- hold_to_ceiling keeps every whole line that fits ---"
out=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib
t = 'a\n' + 'b' * 98
print(repr(wikilib.hold_to_ceiling(t, 46, 'cmd')))
print(repr(wikilib.hold_to_ceiling(t, 100, 'cmd')))")
assert_contains "the first line and a 98-char pointer fill 46 exactly" "('a\\n(cut: 98 more chars; the whole block: cmd)\\n\\n', 'cut')" "$out"
assert_contains "a block at its ceiling stays whole" "'kept')" "$out"

echo "--- a malformed local ceiling does not cost the session report ---"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": null}'
out=$(start); ctx=$(printf '%s' "$out" | field ctx); msg=$(printf '%s' "$out" | field sys)
assert_contains "core still reaches the session" "(wiki root: $LW)" "$ctx"
assert_contains "valid providers still do" "PROVIDER-one" "$ctx"
assert_contains "the bad ceiling is named" "status.d/10-a.sh ceiling must be a positive whole number" "$msg"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'

echo "--- a pointer runs as printed: spaces, \$, relative roots ---"
printf '#!/usr/bin/env bash\necho "SPACED-$(basename "$0")"\nhead -c 2000 /dev/zero | tr "\\0" s; echo; echo SPACED-END\n' > "$LW/status.d/20 week \$X.sh"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000, "status.d/20 week $X.sh": 900}'
out=$(cd "$T" && printf '{"hook_event_name":"SessionStart"}' | CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="wiki" bash "$H/session-status.sh" 2>/dev/null)
ctx=$(printf '%s' "$out" | field ctx)
cmd=$(printf '%s\n' "$ctx" | sed -n 's/^(cut: [0-9]* more chars; the whole block: \(.*\))$/\1/p' | grep 'week' | head -1)
full=$(cd / && eval "$cmd" 2>&1)
assert_contains "a drop-in with a space and a \$ in its name is recovered from / with a relative root" "SPACED-END" "$full"
rm -f "$LW/status.d/20 week \$X.sh"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'
out=$(printf '{"hook_event_name":"SessionStart"}' | python3 "$H/session-status.py" -- "--block" "$H" 2>/dev/null)
assert_contains "a wiki root spelled --block is a root after --, not a flag" "(wiki root: --block)" "$out"

echo "--- recovery runs only the requested provider, for the session's repository ---"
rm -f "$MARK"/*
out=$(cd "$T" && BIG_one=5000 start); ctx=$(printf '%s' "$out" | field ctx)
cmd=$(printf '%s\n' "$ctx" | sed -n 's/^(cut: [0-9]* more chars; the whole block: \(.*\))$/\1/p' | head -1)
assert_contains "the pointer names the session's repository, even when empty" "--repo ''" "$cmd"
rm -f "$MARK"/*
full=$(cd "$T" && eval "BIG_one=5000 $cmd" 2>/dev/null)
assert_contains "it recovers the block" "one-0062" "$full"
assert "and runs no other step" "one" "$(ls "$MARK" | tr '\n' ' ' | sed 's/ $//')"
mkdir -p "$T/other repo"; git -C "$T/other repo" init -q
cat > "$LW/.wiki/ext/blk/r.py" <<'EOF'
import os
print("REPO=[" + os.environ.get("WIKI_REPO", "") + "]")
EOF
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}, {"id": "two", "run": "r.py"}]'
full=$(cd "$T/other repo" && eval "${cmd/ext:blk:one/ext:blk:two}" 2>/dev/null)
assert "replayed from another checkout, the provider sees the session's repository" "REPO=[]" "$full"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}, {"id": "two", "run": "p.py two"}, {"id": "bad", "run": 3}]'
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "ext:blk:bad": 50, "status.d/10-a.sh": 1000}'
full=$(cd "$T" && eval "BIG_one=5000 $cmd" 2>&1); rc=$?
assert "a malformed sibling does not break recovery" "0" "$rc"
assert_contains "of the requested block" "one-0062" "$full"
manifest '[{"id": "one", "run": "p.py one"}, {"id": "quiet", "run": "p.py quiet"}, {"id": "two", "run": "p.py two"}]'
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'

echo "--- long core paths cut a provider, never drop one ---"
LONG="$T/$(printf 'very-long-folder-name-%02d/' $(seq 1 30))"; mkdir -p "$LONG"; TRL="${LONG}t.jsonl"; echo '{}' > "$TRL"
fill=$((9000 - RES - 100 - 700 - 1000))
setcfg "\"context_blocks\": {\"ext:blk:one\": $fill, \"ext:blk:quiet\": 100, \"ext:blk:two\": 700, \"status.d/10-a.sh\": 1000}"
out=$(printf '{"hook_event_name":"SessionStart","source":"compact","transcript_path":"%s"}' "$TRL" \
  | BIG_one=20000 BIG_two=1500 CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
ctx=$(printf '%s' "$out" | field ctx)
assert "within the cap" "yes" "$([ "${#ctx}" -le 9000 ] && echo yes || echo no)"
assert "no provider is dropped whole" "0" "$(printf '%s' "$ctx" | grep -c 'context over budget: dropped')"
assert_contains "the drop-in is there" "DROPIN-10-a.sh" "$ctx"
assert_contains "the recovery pointer is there" "user-turns.py" "$ctx"

echo "--- --measure reports a local cut ---"
mout=$(BIG_one=20000 python3 "$H/session-status.py" --measure "$LW" 2>&1); rc=$?
assert "--measure exits 1 when a provider is cut to its ceiling" "1" "$rc"
assert_contains "naming it as cut" "cut      extension step p.py" "$mout"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'

echo "--- Antigravity keeps a recovery pointer that left the context ---"
fill=$((9000 - RES - 100 - 30 - 1000))
setcfg "\"context_blocks\": {\"ext:blk:one\": $fill, \"ext:blk:quiet\": 100, \"ext:blk:two\": 30, \"status.d/10-a.sh\": 1000}"
out=$(printf '{"hookEventName":"SessionStart","conversationId":"c1"}' | CODEX_THREAD_ID= BIG_one=20000 BIG_two=1000 \
  CLAUDE_PLUGIN_ROOT="$CORE" WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
inj=$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["injectSteps"][0]["systemMessage"]["systemMessage"], end="")')
assert "within the cap" "yes" "$([ "${#inj}" -le 9000 ] && echo yes || echo no)"
assert_contains "the pointer for the block that did not fit survives" "ext:blk:two is over its ceiling of 30 chars; the whole block: " "$inj"
echo "FAIL line 1" > "$LW/.auto-commit-failed"
out=$(printf '{"hookEventName":"SessionStart","conversationId":"c1"}' | CODEX_THREAD_ID= BIG_one=20000 BIG_two=1000 \
  CLAUDE_PLUGIN_ROOT="$CORE" WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
inj=$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["injectSteps"][0]["systemMessage"]["systemMessage"], end="")')
rm -f "$LW/.auto-commit-failed"
assert "with a failure log too: within the cap" "yes" "$([ "${#inj}" -le 9000 ] && echo yes || echo no)"
assert_contains "the large provider is cut, not dropped" "PROVIDER-one" "$inj"
cmd=$(printf '%s' "$inj" | python3 -c 'import re,sys; m = re.search(r"ext:blk:two is over its ceiling of 30 chars; the whole block: (.*?)(?: \| |$)", sys.stdin.read(), re.S); print(m.group(1) if m else "")')
full=$(cd "$T" && eval "BIG_two=1000 $cmd" 2>/dev/null)
assert_contains "the required pointer is whole: it runs and recovers the block" "two-0012" "$full"
for i in 1 2 3 4 5 6 7 8; do printf '#!/usr/bin/env bash\necho TINY-%s-with-some-text\n' "$i" > "$LW/status.d/4$i-tiny-provider-with-a-long-file-name.sh"; done
setcfg '"context_max_chars": 1568, "context_blocks": {"ext:blk:one": 20, "ext:blk:quiet": 20, "ext:blk:two": 20, "status.d/10-a.sh": 1, "status.d/41-tiny-provider-with-a-long-file-name.sh": 1, "status.d/42-tiny-provider-with-a-long-file-name.sh": 1, "status.d/43-tiny-provider-with-a-long-file-name.sh": 1, "status.d/44-tiny-provider-with-a-long-file-name.sh": 1, "status.d/45-tiny-provider-with-a-long-file-name.sh": 1, "status.d/46-tiny-provider-with-a-long-file-name.sh": 1, "status.d/47-tiny-provider-with-a-long-file-name.sh": 1, "status.d/48-tiny-provider-with-a-long-file-name.sh": 1}'
out=$(printf '{"hookEventName":"SessionStart","conversationId":"c1"}' | CODEX_THREAD_ID= BIG_one=500 BIG_two=500 \
  CLAUDE_PLUGIN_ROOT="$CORE" WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
inj=$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["injectSteps"][0]["systemMessage"]["systemMessage"], end="")')
assert "many pointers that leave the context: still within a small cap" "yes" "$([ "${#inj}" -le 1568 ] && echo yes || echo no)"
assert_contains "and they are still named" "ext:blk:two" "$inj"
rm -f "$LW"/status.d/4?-tiny-provider-with-a-long-file-name.sh
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'
clean

echo "--- fit_context never returns more than a budget at or below zero ---"
out=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib
b = [{'name': 'root', 'text': 'r' * 50, 'prio': 0, 'how': 'h'}] + [{'name': 'b%d' % i, 'text': 'y' * 100, 'prio': 10 + i, 'how': 'p' * 300} for i in range(5)]
print(max(len(wikilib.fit_context(b, c)[0]) for c in (-500, -5, 0)))")
assert "a negative or zero budget yields nothing" "0" "$out"
out=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib
print(len(wikilib.recovery_index(['status.d/%02d-x.sh' % i for i in range(40)], 'cmd --block ID', 300)) <= 300)")
assert "the compact recovery index fits its room" "True" "$out"

out=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib
r = wikilib.recovery_index(['status.d/a.sh', 'status.d/b.sh'], ['x' * 500, None], 120)
print(r, '|', len(r) <= 120, '|', 'see one with' in r)")
assert_contains "with no runnable command that fits, the index names the blocks only" "status.d/a.sh, status.d/b.sh | True | False" "$out"
out=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib
print(len(wikilib.cap_message('x' * 100, 40)) <= 40)")
assert "cap_message never exceeds its cap, even below its suffix's length" "True" "$out"

echo "--- final trimming takes from a provider that can absorb it ---"
DEEP="$T/$(printf 'an-even-longer-folder-name-to-push-core-%02d/' $(seq 1 19))"; mkdir -p "$DEEP"; echo '{}' > "${DEEP}t.jsonl"
PAYD=$(printf '{"hook_event_name":"SessionStart","source":"compact","transcript_path":"%s"}' "${DEEP}t.jsonl")
fill=$((9000 - RES - 100 - 700 - 100))
setcfg "\"context_blocks\": {\"ext:blk:one\": $fill, \"ext:blk:quiet\": 100, \"ext:blk:two\": 700, \"status.d/10-a.sh\": 100}"
out=$(printf '%s' "$PAYD" | BIG_one=20000 BIG_two=5000 CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
ctx=$(printf '%s' "$out" | field ctx)
assert "within the cap" "yes" "$([ "${#ctx}" -le 9000 ] && echo yes || echo no)"
assert_contains "the core text is over its reserve here" "an-even-longer-folder-name-to-push-core-19" "$ctx"
assert_contains "the small drop-in keeps its place" "DROPIN-10-a.sh" "$ctx"
setcfg "\"context_max_chars\": $((RES + 800)), \"context_blocks\": {\"ext:blk:one\": 300, \"ext:blk:quiet\": 100, \"ext:blk:two\": 300, \"status.d/10-a.sh\": 100}"
out=$(printf '%s' "$PAYD" | BIG_one=20000 BIG_two=5000 CLAUDE_PLUGIN_ROOT="$CORE" CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null)
ctx=$(printf '%s' "$out" | field ctx); msg=$(printf '%s' "$out" | field sys)
gone=$(printf '%s' "$ctx" | grep -c 'DROPIN-10-a.sh')
named=$(printf '%s' "$msg" | grep -c 'status.d/10-a.sh is over its ceiling')
assert "a provider pushed out by final trimming is either shown or named with its pointer" "yes" "$([ "$gone" -gt 0 ] || [ "$named" -gt 0 ] && echo yes || echo no)"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'

echo "--- Antigravity, not opted in: a warning that fits is shown whole ---"
setcfg; touch "$LW/.push-failed"
agy() { printf '{"hookEventName":"SessionStart","conversationId":"c1"}' | CODEX_THREAD_ID= CLAUDE_PLUGIN_ROOT="$CORE" WIKI_ROOT="$LW" bash "$H/session-status.sh" 2>/dev/null \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["injectSteps"][0]["systemMessage"]["systemMessage"], end="")'; }
full=$(agy); n=${#full}
setcfg "\"context_max_chars\": $n"
assert "the same message at a cap of exactly its length keeps every char" "$n" "$(agy | wc -c | tr -d ' ')"
rm -f "$LW/.push-failed"; setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'

echo "--- recovery returns what session start showed, even from a failing provider ---"
printf '#!/usr/bin/env bash\necho FAILING-HEAD\nhead -c 1500 /dev/zero | tr "\\0" f; echo; echo FAILING-END; exit 7\n' > "$LW/status.d/30-fail.sh"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000, "status.d/30-fail.sh": 800}'
ctx=$(cd "$T" && start | field ctx)
assert_contains "session start shows its head" "FAILING-HEAD" "$ctx"
cmd=$(printf '%s\n' "$ctx" | sed -n 's/^(cut: [0-9]* more chars; the whole block: \(.*\))$/\1/p' | grep 30-fail | head -1)
full=$(cd "$T" && eval "$cmd" 2>/dev/null)
assert_contains "its pointer returns the rest" "FAILING-END" "$full"
rm -f "$LW/status.d/30-fail.sh"; clean

echo "=== step 4: a cut is recorded at session start and reported by the scheduled scan ==="
GD=$(git -C "$LW" rev-parse --absolute-git-dir)
rm -f "$GD/compendium/context-events.tsv"
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'
git -C "$LW" add -A; git -C "$LW" commit -qm "step 4 fixture" >/dev/null 2>&1
mkdir -p "$T/app"; git -C "$T/app" init -q
(cd "$T/app" && BIG_one=5000 start >/dev/null)
(cd "$T/app" && start >/dev/null)
out=$(cd "$LW" && python3 "$LW/hooks/lint.py" --scheduled "$LW" 2>&1); rc=$?
assert "the scheduled scan completes" "0" "$rc"
assert "one cut is reported, from the wiki directory, though it happened in another checkout" "1" "$(printf '%s\n' "$out" | grep -c '^  CONTEXT-CUT ext:blk:one ')"
assert_contains "with its sizes and repository" "CONTEXT-CUT ext:blk:one cut 5015 of 2000 chars" "$out"
assert_contains "and repository" "(repo app)" "$out"
assert_contains "the counts say how many sessions were seen" "context-cuts=1 context-starts=2" "$(printf '%s\n' "$out" | tail -1)"
sleep 1; git -C "$LW" commit -q --allow-empty -m later --no-verify   # a later second: the cutoff second counts
out=$(cd "$LW" && python3 "$LW/hooks/lint.py" --scheduled --since HEAD "$LW" 2>&1)
assert_contains "--since a later commit leaves earlier events out" "context-cuts=0 context-starts=0" "$(printf '%s\n' "$out" | tail -1)"
setcfg; git -C "$LW" add -A; git -C "$LW" commit -qm "opt out" >/dev/null 2>&1
rm -f "$GD/compendium/context-events.tsv"
(cd "$T/app" && BIG_one=5000 start >/dev/null)
assert "a wiki without context_blocks records nothing" "no" "$([ -e "$GD/compendium/context-events.tsv" ] && echo yes || echo no)"
out=$(cd "$LW" && python3 "$LW/hooks/lint.py" --scheduled "$LW" 2>&1)
assert_contains "and reports zero" "context-cuts=0 context-starts=0" "$(printf '%s\n' "$out" | tail -1)"
python3 - "$GD/compendium/context-events.tsv" <<'PY'
import os, sys
os.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)
with open(sys.argv[1], "w") as fh:
    fh.write("".join("2099-01-01T00:00:00Z\tstart\t\t0\t0\t0\t\n" for _ in range(700)))
PY
setcfg '"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'
start >/dev/null
assert "the event file keeps the newest 500 lines" "500" "$(wc -l < "$GD/compendium/context-events.tsv" | tr -d ' ')"
rm -f "$GD/compendium/context-events.tsv"; clean

echo "=== step 4 review ==="
EV="$GD/compendium/context-events.tsv"
CB='"context_blocks": {"ext:blk:one": 2000, "ext:blk:quiet": 100, "ext:blk:two": 700, "status.d/10-a.sh": 1000}'
sched() { (cd "$LW" && python3 "$LW/hooks/lint.py" --scheduled "$@" "$LW" 2>&1); }
setcfg "$CB"; git -C "$LW" add -A; git -C "$LW" commit -qm "review fixture" >/dev/null 2>&1
rm -f "$EV"
# Many writers at once: every row survives.
python3 - "$H" "$LW" <<'PY'
import subprocess, sys
code = ("import sys; sys.path.insert(0, sys.argv[1]); import wikilib\n"
        "wikilib.record_context_events(sys.argv[2], [('2099-01-01T00:00:00Z', 'start', '', 0, 0, 0, 'w')] * 20)")
ps = [subprocess.Popen([sys.executable, "-c", code, sys.argv[1], sys.argv[2]]) for _ in range(24)]
for p in ps:
    p.wait()
PY
assert "concurrent writers lose no rows" "480" "$(wc -l < "$EV" | tr -d ' ')"
# A corrupt file: session start still delivers, the scan still completes and keeps valid rows.
printf '\377\376 not text\n2099-01-01T00:00:00Z\text:blk:two\tcut\t\302\262\t700\t600\tapp\n2099-01-01T00:00:00Z\tstart\t\t0\t0\t0\tapp\n' > "$EV"
ctx=$(cd "$T/app" && start | field ctx)
assert_contains "a corrupt event file leaves session start whole" "PROVIDER-one" "$ctx"
out=$(sched --since HEAD); rc=$?
assert "and the scan completes" "0" "$rc"
assert_contains "counting the valid rows" "context-starts=2" "$(printf '%s\n' "$out" | tail -1)"
assert "a row with a non-ASCII size is skipped" "0" "$(printf '%s\n' "$out" | grep -c 'CONTEXT-CUT ext:blk:two')"
# --since an annotated tag, and a name that is both a branch and a file.
git -C "$LW" tag -a -m t rev-tag HEAD; git -C "$LW" branch both HEAD; : > "$LW/both"
out=$(sched --since rev-tag); rc=$?
assert "--since an annotated tag completes" "0" "$rc"
assert_contains "and counts after its commit" "context-starts=2" "$(printf '%s\n' "$out" | tail -1)"
out=$(sched --since both); rc=$?
assert "--since a name that is also a file completes" "0" "$rc"
assert_contains "and uses the commit's time" "context-starts=2" "$(printf '%s\n' "$out" | tail -1)"
rm -f "$LW/both"; git -C "$LW" tag -d rev-tag >/dev/null; git -C "$LW" branch -D both >/dev/null
# An event in the cutoff commit's own second is counted.
ct=$(git -C "$LW" show -s --format=%ct HEAD)
python3 - "$EV" "$ct" <<'PY'
import datetime, sys
t = datetime.datetime.fromtimestamp(int(sys.argv[2]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
open(sys.argv[1], "w").write(f"{t}\tstart\t\t0\t0\t0\tapp\n")
PY
assert_contains "an event in the cutoff second counts" "context-starts=1" "$(sched --since HEAD | tail -1)"
# Opting out hides rows already recorded.
printf '2099-01-01T00:00:00Z\text:blk:one\tcut\t5000\t2000\t1900\tapp\n2099-01-01T00:00:00Z\tstart\t\t0\t0\t0\tapp\n' > "$EV"
setcfg; git -C "$LW" add -A; git -C "$LW" commit -qm "opt out again" >/dev/null 2>&1
out=$(sched)
assert_contains "an opted-out wiki reports zero though rows remain" "context-cuts=0 context-starts=0" "$(printf '%s\n' "$out" | tail -1)"
assert "and no CONTEXT-CUT line" "0" "$(printf '%s\n' "$out" | grep -c 'CONTEXT-CUT')"
# A wiki with only drop-ins still names the session's repository.
rm -f "$EV"
setcfg '"context_blocks": {"status.d/10-a.sh": 5}'
python3 - "$LW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["extensions"] = []
json.dump(c, open(p, "w"), indent=2)
PY
git -C "$LW" add -A; git -C "$LW" commit -qm "drop-ins only" >/dev/null 2>&1
(cd "$T/app" && start >/dev/null)
assert_contains "a drop-in-only wiki records the repository" "(repo app)" "$(sched | grep 'CONTEXT-CUT status.d/10-a.sh')"
# Core's failure excerpt, when shortened, is recorded too.
rm -f "$EV"
setcfg "$CB"; git -C "$LW" add -A; git -C "$LW" commit -qm "back in" >/dev/null 2>&1
python3 -c 'import sys; open(sys.argv[1], "w").write("".join("  FAIL line %03d of the gate output ........................................\n" % i for i in range(200)))' "$LW/.auto-commit-failed"
(cd "$T/app" && start >/dev/null)
rm -f "$LW/.auto-commit-failed"
assert_contains "a shortened failure excerpt is recorded" "CONTEXT-CUT core:auto-commit-failure cut" "$(sched)"
rm -f "$EV"; clean

echo "=== step 4 review, round 2 ==="
setcfg "$CB"; git -C "$LW" add -A; git -C "$LW" commit -qm "round 2" >/dev/null 2>&1
rm -rf "$EV" "$EV.lock"
# Something that is not a lock at the lock path: session start goes on at once.
mkdir -p "$EV.lock"
t0=$(python3 -c 'import time; print(time.time())')
ctx=$(cd "$T/app" && start | field ctx)
t1=$(python3 -c 'import time; print(time.time())')
assert_contains "an unusable lock path leaves session start whole" "PROVIDER-one" "$ctx"
assert "and costs it no wait" "yes" "$(python3 -c "print('yes' if $t1 - $t0 < 2.5 else 'no')")"
rm -rf "$EV.lock" "$EV"
# A lock file left by a writer that died does not hold the next one.
: > "$EV.lock"; touch -t 202001010000 "$EV.lock"
(cd "$T/app" && start >/dev/null)
assert "a left-over lock file does not stop the record" "1" "$(grep -c "$(printf '\tstart\t')" "$EV" 2>/dev/null || echo 0)"
# Rows with an absurd size or an impossible date are skipped; valid rows still count.
python3 - "$EV" <<'PY'
import sys
open(sys.argv[1], "a").write("2099-01-01T00:00:00Z\text:blk:two\tcut\t" + "9" * 5000 + "\t700\t600\tapp\n"
                             "9999-99-99T99:99:99Z\tstart\t\t0\t0\t0\tapp\n")
PY
out=$(sched); rc=$?
assert "the scan completes over an absurd row" "0" "$rc"
assert_contains "counting only the valid start" "context-cuts=0 context-starts=1" "$(printf '%s\n' "$out" | tail -1)"
# The excerpt says when it left log lines out, even when its pointer is longer than they were.
r=$(python3 -c "import sys; sys.path.insert(0, '$H'); import wikilib
t, omitted = wikilib.failure_excerpt('head:\n', 'a\nb\nc\n', '/' + 'p' * 200, 60, report=True)
print(omitted)")
assert "a shortened excerpt reports the lines it left out" "3" "$r"
# A record that cannot replace the file leaves no staging copy behind.
rm -rf "$EV" "$EV.lock"; mkdir -p "$EV"; : > "$EV/keep"
(cd "$T/app" && start >/dev/null); (cd "$T/app" && start >/dev/null)
assert "a failed replace leaves no staging file" "0" "$(ls "$GD/compendium" | grep -c '\.tmp$')"
rm -rf "$EV" "$EV.lock"; clean

echo "--- built-in signals declares an id ---"
python3 - "$H/ext/signals/ext.json" <<'PY'
import json, sys
steps = json.load(open(sys.argv[1]))["phases"]["session-context"]
assert all(s.get("id") for s in steps), steps
PY
assert "every built-in session-context step has an id" "0" "$?"

rm -rf "$T"
finish
