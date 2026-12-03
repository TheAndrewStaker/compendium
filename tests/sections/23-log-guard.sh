#!/usr/bin/env bash
# log guard Stop feedback and log-guard.py tokenized work/log detection.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- log guard: work with no wiki trace is reported once as Stop feedback, after the commit ---"
LG="$(mktemp -d)/wiki"
mkdir -p "$LG"/{initiatives,journal,hooks}
cp -r "$H"/* "$LG/hooks/" 2>/dev/null
chmod +x "$LG"/hooks/*.sh "$LG"/hooks/*.py "$LG/hooks/pre-commit" 2>/dev/null
printf '{"auto_commit": true, "log_guard": {"enabled": true}}\n' > "$LG/wiki.config.json"
printf -- '---\ntype: index\ntitle: K\n---\nmap\n' > "$LG/KNOWLEDGE.md"
printf -- '---\ntype: initiative\ntitle: A\ntimestamp: 2026-01-01\nnext: go\n---\nx\n' > "$LG/initiatives/a.md"
wt_enable "$LG"
printf '/.auto-commit-failed\n' > "$LG/.gitignore"
git -C "$LG" init -q; git -C "$LG" config user.name t; git -C "$LG" config user.email t@t
git -C "$LG" config core.hooksPath hooks
git -C "$LG" add -A && git -C "$LG" commit -qm init >/dev/null 2>&1
OUTSIDE="$(mktemp -d)"
# tcall <transcript> <tool> <input-json> [cwd] [stdout] [stderr] [error]: append one tool call and its
# result to a transcript, the way Claude Code records them. The log guard reads only this.
# MSYS2_ARG_CONV_EXCL: Git Bash would otherwise rewrite a /usr/... argument into a Windows path.
tcall() { MSYS2_ARG_CONV_EXCL='*' python3 - "$@" <<'PYEOF'
import json, sys, uuid
tr, name, inp = sys.argv[1:4]
cwd, out, err, bad = (sys.argv[4:8] + ["", "", "", ""])[:4]
i = uuid.uuid4().hex
os_ = __import__("os"); os_.makedirs(os_.path.dirname(tr), exist_ok=True)
import datetime, time
time.sleep(0.002)  # distinct, ordered timestamps, as real transcripts carry
ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
with open(tr, "a", encoding="utf-8") as fh:
    e = {"type": "assistant", "timestamp": ts, "message": {"content": [{"type": "tool_use", "id": i, "name": name, "input": json.loads(inp)}]}}
    if cwd:
        e["cwd"] = cwd
    fh.write(json.dumps(e) + "\n")
    fh.write(json.dumps({"type": "user", "toolUseResult": {"stdout": out, "stderr": err},
                         "message": {"content": [{"type": "tool_result", "tool_use_id": i, "content": out + err, **({"is_error": True} if bad else {})}]}}) + "\n")
PYEOF
}
TR="$(dirname "$LG")/s1.jsonl"
stop() { printf '{"hook_event_name":"Stop","stop_hook_active":%s,"session_id":"s1","transcript_path":"%s"}' "$1" "$TR" | WIKI_ROOT="$LG" bash "$H/auto-commit.sh" 2>&1; }
feedback() { printf '%s' "$1" | python3 -c 'import json,sys
try: d=json.loads(sys.stdin.read())
except ValueError: print("none"); sys.exit()
h=d.get("hookSpecificOutput") or {}
print("yes" if h.get("hookEventName")=="Stop" and h.get("additionalContext") and "decision" not in d else "no")'; }
tcall "$TR" Bash '{"command":"git commit -m x"}' "$OUTSIDE"
tcall "$TR" Bash '{"command":"git commit -m y"}' "$LG"
tcall "$TR" Write "{\"file_path\":\"$OUTSIDE/code.py\"}"
printf 'edited\n' >> "$LG/initiatives/a.md"
head0=$(git -C "$LG" rev-parse HEAD)
out=$(stop false); rc=$?
assert "the stop exits 0, so no hook error is shown" "0" "$rc"
assert "and stdout is only Stop additionalContext JSON" "yes" "$(feedback "$out")"
assert_contains "a commit outside the wiki is the one work event" "1 work event(s)" "$out"
assert_contains "with the work named" "git commit -m x" "$out"
# The command is quoted for paste: bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-fm" set ...
# (JSON-escaped in stdout).
assert_contains "and the way to log" 'bin/wiki-fm\" set' "$out"
assert "the wiki change was still committed first" "yes" "$([ "$(git -C "$LG" rev-parse HEAD)" != "$head0" ] && echo yes || echo no)"
out=$(stop true); rc=$?
assert "a continuation is never blocked" "0" "$rc"
tcall "$TR" Bash '{"command":"wiki-fm set initiatives/a.md next=\"x\""}' "$LG" "" "wiki-fm: refused, initiatives/a.md would fail the commit gate"
out=$(stop false); rc=$?
assert "a refused log command does not satisfy the guard" "yes" "$(feedback "$out")"
tcall "$TR" Bash '{"command":"wiki-fm set initiatives/a.md next=\"done\""}' "$LG" "set initiatives/a.md: next (1w)"
out=$(stop false); rc=$?
assert "after a log the stop passes" "0" "$rc"
assert "silently" "" "$out"
tcall "${TR%.jsonl}/subagents/agent-sub1.jsonl" Bash '{"command":"gh pr create --fill"}' "$OUTSIDE"
out=$(stop false); rc=$?
assert "a subagent's PR, in its own transcript beside the session's, is work" "yes" "$(feedback "$out")"
# notes/, not a log dir: writing an initiatives/ page would itself count as logging.
mkdir -p "$LG/notes"
tcall "$TR" Write "{\"file_path\":\"$LG/notes/b.md\"}"
printf -- '---\ntype: notes\ntitle: B\n---\n[gone](missing.md)\n' > "$LG/notes/b.md"
out=$(printf '{"hook_event_name":"Stop","stop_hook_active":false,"session_id":"s1","transcript_path":"%s"}' "$TR" | WIKI_ROOT="$LG" bash "$H/auto-commit.sh" 2>/dev/null)
err=$(printf '{"hook_event_name":"Stop","stop_hook_active":false,"session_id":"s1","transcript_path":"%s"}' "$TR" | WIKI_ROOT="$LG" bash "$H/auto-commit.sh" 2>&1 >/dev/null); rc=$?
assert "a gate failure on the session's own page still blocks" "2" "$rc"
assert_contains "with the guard's reason on stderr" "work event(s)" "$err"
assert "and no JSON on stdout" "" "$out"
rm -f "$LG/notes/b.md"
tcall "$TR" Edit "{\"file_path\":\"$LG/journal/2026-01-01.md\"}"
out=$(stop false); rc=$?
assert "a journal edit is a log" "" "$out"
out=$(printf '{"hook_event_name":"SessionEnd","session_id":"s1","transcript_path":"%s"}' "$TR" | WIKI_ROOT="$LG" bash "$H/auto-commit.sh" 2>&1); rc=$?
assert "SessionEnd reports nothing" "0" "$rc"
assert "and leaves no session record behind" "no" "$([ -e "$LG/.git/compendium/sessions" ] && echo yes || echo no)"
printf '{"auto_commit": true, "log_guard": {"enabled": false}}\n' > "$LG/wiki.config.json"
wt_enable "$LG"
tcall "$TR" Bash '{"command":"git commit -m z"}' "$OUTSIDE"
out=$(stop false); rc=$?
assert "disabled, nothing is reported" "" "$out"
rm -rf "$(dirname "$LG")" "$OUTSIDE"

echo "--- log-guard: tokenized work and log detection, read from the transcript ---"
SR="$(mktemp -d)/wiki"
mkdir -p "$SR"/{initiatives,journal,hooks}
printf '{"log_guard": {"enabled": true, "work_commands": ["git commit", "gh pr create", "jaspr submit"]}}\n' > "$SR/wiki.config.json"
git -C "$SR" init -q
OUTS="$(mktemp -d)"
SRT="$(dirname "$SR")/t"
# ev <id>: the event kinds log-guard reads from transcript <id> (one tool call each).
ev() { printf '{"transcript_path":"%s/%s.jsonl"}' "$SRT" "$1" | python3 "$X/log-guard.py" "$SR" --events | tr '\n' ' '; }
# rec <id> <cwd> <command> <stdout> <stderr>: a one-call transcript.
rec() { tcall "$SRT/$1.jsonl" Bash "$(MSYS2_ARG_CONV_EXCL='*' python3 -c 'import json,sys; print(json.dumps({"command": sys.argv[1]}))' "$3")" "$2" "$4" "$5"; }
rec g1 "$OUTS" 'grep -rn "git commit" docs/' '' ''
assert "a grep for the words is not work" "" "$(ev g1)"
rec g2 "$SR" "git -C $OUTS commit -m x" '' ''
assert "git -C outside the wiki, run from the wiki, is work" "work " "$(ev g2)"
rec g3 "$OUTS" "cd $SR && git commit -m y" '' ''
assert "a cd into the wiki before the commit is not work" "" "$(ev g3)"
rec g4 "$OUTS" "git commit -m z" 'nothing to commit, working tree clean' ''
assert "a commit with nothing to commit is not work" "" "$(ev g4)"
rec g5 "$OUTS" "jaspr submit" '' ''
assert "a configured tool is work" "work " "$(ev g5)"
rec g6 "$OUTS" "/usr/bin/git -c core.hooksPath=/dev/null commit -m w" '' ''
assert "a path to git with a -c flag is work" "work " "$(ev g6)"
rec g7 "$OUTS" "GIT_AUTHOR_DATE=now git commit -m v" '' ''
assert "a commit behind an environment assignment is work" "work " "$(ev g7)"
rec l9 "$SR" "wiki-fm set initiatives/a.md next=x" 'set initiatives/a.md: next (1w)' 'wiki-fm: validation skipped (extension x failed: y)'
assert "a wiki-fm write with a skipped-validation note is still a log" "log " "$(ev l9)"
rec l1 "$SR" "cat hooks/journal-append.sh" '' ''
assert "reading the journal script is not a log" "" "$(ev l1)"
rec l2 "$SR" "bash hooks/journal-append.sh \"10:00 · x · y\"" '' ''
assert "running it is a log" "log " "$(ev l2)"
rec l3 "$SR" "wiki-fm set initiatives/nope.md next=x" '' 'wiki-fm: page has no frontmatter block'
assert "a failed wiki-fm is not a log" "" "$(ev l3)"
rec l4 "$SR" "wiki-fm set initiatives/a.md next=x" 'set initiatives/a.md: next (1w)' ''
assert "a successful wiki-fm is a log" "log " "$(ev l4)"
rec l6 "$SR" "bash \"$SR/hooks/wiki-python.sh\" \"$SR/bin/wiki-fm\" set initiatives/a.md next=x" 'set initiatives/a.md: next (1w)' ''
assert "wiki-fm through the launcher, as the skills document it, is a log" "log " "$(ev l6)"
tcall "$SRT/l7.jsonl" Bash '{"command":"bash hooks/journal-append.sh \"10:00 · x · y\""}' "$SR" "" "mkdir: Permission denied" 1
assert "a journal command the tool reports as failed is not a log" "" "$(ev l7)"
tcall "$SRT/l8.jsonl" Write "{\"file_path\":\"$SR/journal/2026-01-02.md\"}" "" "" "" 1
assert "a failed journal write is not a log" "" "$(ev l8)"
tcall "$SRT/l5.jsonl" Edit "{\"file_path\":\"$SR/initiatives/index.md\"}"
assert "an index edit is not a log" "" "$(ev l5)"
rec q1 "$OUTS" $'cat > /tmp/msg <<\'EOF\'\ngit commit -m x\nEOF' '' ''
assert "a commit line inside a heredoc body is not work" "" "$(ev q1)"
rec q2 "$SR" $'cat > /tmp/notes <<EOF\nwiki-fm set initiatives/a.md next=x\nEOF' '' ''
assert "a wiki-fm line inside a heredoc body is not a log" "" "$(ev q2)"
rec q3 "$OUTS" 'echo "done; git commit -m x"' '' ''
assert "a commit inside a quoted string is not work" "" "$(ev q3)"
rec q4 "$SR" "printf '%s\\n' 'a | wiki-fm set initiatives/a.md next=x'" '' ''
assert "a wiki-fm inside a quoted string is not a log" "" "$(ev q4)"
rec q5 "$OUTS" $'cat > /tmp/m <<-\'EOF\'\n\tmsg; ok\n\tEOF\ngit commit -F /tmp/m' '' ''
assert "a commit after a heredoc is still work" "work " "$(ev q5)"
rec q6 "$SR" $'cat >> initiatives/a.md <<\'EOF\'\n- entry; with | marks\nEOF' '' ''
assert "an append to a page through a heredoc is a log" "log " "$(ev q6)"
rec q7 "$SR" $'python3 - <<\'EOF\'\np=\'initiatives/a.md\'; s=open(p).read()\nopen(p, \'w\').write(s + \'x\')\nEOF' '' ''
assert "a python heredoc that rewrites a page is a log" "log " "$(ev q7)"
rec q8 "$SR" $'wiki-commit -m "$(cat <<\'EOF\'\nnotes: mv a b; cp c d initiatives/a.md\nEOF\n)"' '' ''
assert "a page named in a commit message heredoc is not a log" "" "$(ev q8)"
rec q9 "$SR" $'python3 - <<\'EOF\'\np=\'analyses/index.md\'; s=open(p).read()\nopen(p, \'w\').write(s + \'- [B](../initiatives/a.md): x\')\nEOF' '' ''
assert "a script that writes another page and links to one is not a log" "" "$(ev q9)"
rec q10 "$SR" "sed -i '' 's/a/b/' initiatives/a.md" '' ''
assert "sed -i on a page is a log" "log " "$(ev q10)"
rm -rf "$(dirname "$SR")" "$OUTS"

finish
