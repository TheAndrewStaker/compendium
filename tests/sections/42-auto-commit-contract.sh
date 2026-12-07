#!/usr/bin/env bash
# The auto-commit hook's contract, independent of how it is implemented: what it must leave
# alone (another session's staging, Codex turns), what it records (session-end.log), and how
# its lock behaves (a stale lock is taken over; a block or an exit releases it). Written before
# the hook moved from bash to one Python interpreter, and run against both.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

# fresh <dir>: a one-page wiki with a clean tree and auto-commit on, no remote.
fresh() {
  git -C "$1" init -q
  git -C "$1" config user.name test
  git -C "$1" config user.email test@example.invalid
  printf '{"auto_commit": true, "auto_push": false}\n' > "$1/wiki.config.json"
  # typed pages (the lint refuses an edit that leaves a page untyped); their orphan and island
  # backlog is recorded with --baseline so the gate passes an unrelated edit
  printf -- '---\ntype: concept\ntitle: Page\nstale_after: "2999-01-01"\n---\ninitial\n' > "$1/page.md"
  printf -- '---\ntype: concept\ntitle: Other\nstale_after: "2999-01-01"\n---\nother\n' > "$1/other.md"
  git -C "$1" add -A
  python3 "$H/lint.py" --baseline "$1" >/dev/null
  git -C "$1" add -A
  git -C "$1" commit -qm initial
}
hook() { WIKI_ROOT="$1" bash "$H/auto-commit.sh"; }

echo "--- another session's staging is not this hook's to commit or unstage ---"
A="$(mktemp -d)"; fresh "$A"
printf 'staged by someone else\n' >> "$A/other.md"; git -C "$A" add other.md
printf 'unstaged edit\n' >> "$A/page.md"
staged_blob=$(git -C "$A" ls-files -s other.md | cut -d' ' -f2)
printf '{}\n' | hook "$A" >/dev/null 2>&1; rc=$?
assert "the hook succeeds" "0" "$rc"
assert "it commits the whole tree's changes" "" "$(git -C "$A" status --porcelain -- page.md)"
assert "the other session's staged blob is still staged as it was" "$staged_blob" \
  "$(git -C "$A" ls-files -s other.md | cut -d' ' -f2)"
rm -rf "$A"

echo "--- Codex turns are not this hook's: no commit, exit 0 ---"
A="$(mktemp -d)"; fresh "$A"; printf 'x\n' >> "$A/page.md"; before=$(git -C "$A" rev-parse HEAD)
printf '{"turn_id":"t1"}\n' | hook "$A" >/dev/null 2>&1; rc=$?
assert "a payload with turn_id exits 0" "0" "$rc"
printf '{"model":"m"}\n' | hook "$A" >/dev/null 2>&1; rc=$?
assert "a payload with model exits 0" "0" "$rc"
printf '{}\n' | CODEX_THREAD_ID=t WIKI_ROOT="$A" bash "$H/auto-commit.sh" >/dev/null 2>&1; rc=$?
assert "CODEX_THREAD_ID exits 0" "0" "$rc"
assert "and none of them commits" "$before" "$(git -C "$A" rev-parse HEAD)"
rm -rf "$A"

echo "--- SessionEnd: commits a dirty tree and logs start and end ---"
A="$(mktemp -d)"; fresh "$A"; printf 'x\n' >> "$A/page.md"; before=$(git -C "$A" rev-parse HEAD)
printf '{"hook_event_name":"SessionEnd","transcript_path":"/t/abc.jsonl"}\n' | hook "$A" >/dev/null 2>&1; rc=$?
assert "SessionEnd exits 0" "0" "$rc"
# The commit may land after the hook returns (a worker finishes it); wait for it, bounded.
for _ in $(seq 1 60); do [ -z "$(git -C "$A" status --porcelain)" ] && break; sleep 0.25; done
assert "the dirty tree is committed" "" "$(git -C "$A" status --porcelain)"
log="$A/.git/compendium/session-end.log"
for _ in $(seq 1 40); do grep -q "	end	" "$log" 2>/dev/null && break; sleep 0.25; done
assert_contains "the log has a start line naming the transcript" "	start	abc.jsonl" "$(cat "$log" 2>/dev/null)"
assert_contains "and an end line with the exit code" "rc=0" "$(cat "$log" 2>/dev/null)"
python3 - "$log" <<'PY'
import sys
p = sys.argv[1]
with open(p, "a", encoding="utf-8") as fh:
    for i in range(600):
        fh.write(f"2026-01-01 00:00:00\tstart\told{i}.jsonl\n")
PY
printf '{"hook_event_name":"SessionEnd","transcript_path":"/t/new.jsonl"}\n' | hook "$A" >/dev/null 2>&1
for _ in $(seq 1 40); do grep -q "new.jsonl	rc=" "$log" 2>/dev/null && break; sleep 0.25; done
assert "the log keeps the newest 500 lines" "yes" "$([ "$(wc -l < "$log")" -le 500 ] && echo yes || echo no)"
assert_contains "including the newest run" "new.jsonl" "$(tail -3 "$log")"
rm -rf "$A"

echo "--- the lock: a live one makes the hook a no-op, a stale one is taken over, an exit releases it ---"
A="$(mktemp -d)"; fresh "$A"; printf 'x\n' >> "$A/page.md"; before=$(git -C "$A" rev-parse HEAD)
lock="$A/.git/wiki-auto-commit.lock"
# A pid that is certainly not running: a finished child's.
bash -c 'exit 0' & dead=$!; wait "$dead"
mkdir "$lock"; printf '%s\n' "$dead" > "$lock/pid"
touch -d '2020-01-01 00:00:00' "$lock/pid" "$lock" 2>/dev/null || true
printf '{}\n' | hook "$A" >/dev/null 2>&1; rc=$?
assert "a stale lock is taken over" "0" "$rc"
assert "and the commit happens" "yes" "$([ "$(git -C "$A" rev-parse HEAD)" != "$before" ] && echo yes || echo no)"
assert "the lock is released after the run" "no" "$([ -e "$lock" ] && echo yes || echo no)"
rm -rf "$A"

echo "--- a session blocked on its own page releases the lock ---"
A="$(mktemp -d)/wiki"; cp -r "$W" "$A"
TR="$(dirname "$A")/t.jsonl"
printf -- '---\ntype: concept\ntitle: Broken\n---\nSee [x](missing-target.md).\n' > "$A/concepts/broken.md"
python3 - "$TR" "$A/concepts/broken.md" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    fh.write(json.dumps({"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "Write", "input": {"file_path": sys.argv[2], "content": "x"}}]}}) + "\n")
PY
out=$(printf '{"transcript_path":"%s"}\n' "$TR" | hook "$A" 2>&1); rc=$?
assert "the writer is blocked (exit 2)" "2" "$rc"
assert_contains "naming its page" "concepts/broken.md" "$out"
assert "and the lock is released" "no" "$([ -e "$A/.git/wiki-auto-commit.lock" ] && echo yes || echo no)"
rm -rf "$(dirname "$A")"

echo "--- invoked by a relative path, it still runs ---"
A="$(mktemp -d)"; fresh "$A"; printf 'x\n' >> "$A/page.md"; before=$(git -C "$A" rev-parse HEAD)
(cd "$H/.." && printf '{}\n' | WIKI_ROOT="$A" bash hooks/auto-commit.sh >/dev/null 2>&1)
assert "a relative invocation commits" "yes" "$([ "$(git -C "$A" rev-parse HEAD)" != "$before" ] && echo yes || echo no)"
rm -rf "$A"

echo "--- an index_fm refusal reaches the session that wrote the index ---"
A="$(mktemp -d)/wiki"; cp -r "$W" "$A"
TR="$(dirname "$A")/t.jsonl"
# the shared fixture's lint_skip passes its indexes over: drop that entry so the rule applies
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c.get('lint_skip',{}).pop('index-fm',None); json.dump(c, open(p,'w'), indent=2)" "$A/wiki.config.json"
git -C "$A" add -A; git -C "$A" commit -qm unskip --no-verify
{ printf -- '---\ntype: index\ntitle: Concepts\n---\n\n'; cat "$A/concepts/index.md"; } > "$A/idx.tmp"; mv "$A/idx.tmp" "$A/concepts/index.md"
python3 - "$TR" "$A/concepts/index.md" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    fh.write(json.dumps({"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "Write", "input": {"file_path": sys.argv[2], "content": "x"}}]}}) + "\n")
PY
out=$(printf '{"transcript_path":"%s"}\n' "$TR" | hook "$A" 2>&1); rc=$?
assert "the writer is blocked (exit 2)" "2" "$rc"
assert_contains "naming the index" "PORT-INDEXFM concepts/index.md" "$out"
rm -rf "$(dirname "$A")"

finish
