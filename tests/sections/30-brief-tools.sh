#!/usr/bin/env bash
# wiki-brief-facts bindings/worktrees/staleness; maintained tools on the board.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- wiki-brief-facts: bindings, worktrees, staleness ---"
BF="$(mktemp -d)"; BW="$BF/wiki"; BR="$BF/code"
mkdir -p "$BW/initiatives" "$BW/journal" "$BR"
old=$(python3 -c 'import datetime; print(datetime.date.today() - datetime.timedelta(days=30))')
now=$(date +%Y-%m-%d)
printf '{"repos_root": "%s", "initiative_schema": {"next_stale_days": 14}}\n' "$BR" > "$BW/wiki.config.json"
printf -- '---\ntype: initiative\ntitle: Alpha\nassignment_status: active\nnext: "Alpha position."\nnext_set: %s\nrepos:\n  - proj\n  - missing-repo\n---\nbody\n' "$old" > "$BW/initiatives/alpha.md"
printf -- '---\ntype: initiative\ntitle: Beta\nassignment_status: active\nnext: Beta position.\nnext_set: %s\nnext_checked: %s\nrepos: ["other", "proj2"]\n---\nbody\n' "$old" "$now" > "$BW/initiatives/beta.md"
printf -- '---\ntype: initiative\ntitle: Gamma\nassignment_status: parked\nnext: Gamma.\nrepos: [proj]\n---\nbody\n' > "$BW/initiatives/gamma.md"
printf -- '---\ntype: journal\n---\n- 10:00 · alpha · a tagged line\n- 10:01 · beta · not alpha\n' > "$BW/journal/$now.md"
git -C "$BW" init -q; git -C "$BW" add -A; git -C "$BW" -c user.name=t -c user.email=t@t commit -qm init
for r in proj proj2; do
  git init -q "$BR/$r"; git -C "$BR/$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$r work"
done
git -C "$BR/proj2" worktree add -q "$BF/proj2-wt" >/dev/null 2>&1
bf() { (cd "$1" && shift && python3 "$WT/bin/wiki-brief-facts" --root "$BW" "$@" 2>&1); }
out=$(bf "$BR/proj"); rc=$?
assert "a block-list repos: binds the repository" "0" "$rc"
assert_contains "the bound initiative is resolved" "Initiative: alpha" "$out"
assert_contains "a block list prints as a list" "repos: proj, missing-repo" "$out"
assert_contains "an old position is STALE" "(STALE: verify it" "$out"
assert_contains "the tagged journal line shows" "a tagged line" "$out"
assert "an untagged journal line does not" "0" "$(printf '%s' "$out" | grep -c 'not alpha')"
assert_contains "repository commits come with their ref" "proj work" "$out"
assert_contains "a repository not checked out is reported" "Repository missing-repo: not checked out" "$out"
out=$(bf "$BF/proj2-wt"); rc=$?
assert "a linked worktree resolves to its repository" "0" "$rc"
assert_contains "a quoted flow list binds" "Initiative: beta" "$out"
assert "a re-verified position is not stale" "0" "$(printf '%s' "$out" | grep -c STALE)"
sed -i.bak 's/repos: \[proj\]/repos: [proj]/; s/assignment_status: parked/assignment_status: active/' "$BW/initiatives/gamma.md"
rm "$BW/initiatives/gamma.md.bak"; git -C "$BW" -c user.name=t -c user.email=t@t commit -qam reopen
out=$(bf "$BR/proj"); rc=$?
assert "several bound initiatives exit 3" "3" "$rc"
assert_contains "and are listed for a choice" "gamma" "$out"
out=$(bf "$BF"); rc=$?
assert "outside a repository with no slug exits 2" "2" "$rc"
assert_contains "wiki-fm get reads a block list" "repos: [proj, missing-repo]" \
  "$(python3 "$CORE/bin/wiki-fm" get "$BW/initiatives/alpha.md" repos)"
rm -rf "$BF"

echo "--- tools: use_for lists a tool for every session; maintained is never ranked ---"
TW="$(mktemp -d)/wiki"; mkdir -p "$TW/initiatives"
printf '{"initiative_schema": {"assignment_kind": ["self"], "assignment_status": ["active", "maintained", "parked", "done"], "active_max": 1, "next_stale_days": 14, "use_for_max_words": 12}}\n' > "$TW/wiki.config.json"
printf -- '---\ntype: initiative\ntitle: Work\nassignment_kind: self\nassignment_status: active\nnext: Ship it.\n---\nb\n' > "$TW/initiatives/work.md"
printf -- '---\ntype: initiative\ntitle: Recorder\nassignment_kind: self\nassignment_status: maintained\nuse_for: "transcribing a meeting recording: run rec, then transcribe-meeting"\nnext: Warn on a silent mic.\nnext_set: 2001-01-01\nrepos: [recorder]\n---\nb\n' > "$TW/initiatives/recorder.md"
printf -- '---\ntype: initiative\ntitle: Engine\nassignment_kind: self\nassignment_status: parked\nuse_for: "something no longer kept up"\nnext: n.\n---\nb\n' > "$TW/initiatives/engine.md"
wt_enable "$TW"
git -C "$TW" init -q; git -C "$TW" add -A; git -C "$TW" -c user.name=t -c user.email=t@t commit -qm init
out=$(python3 "$X/board.py" "$TW")
assert_contains "a maintained page with use_for is listed under Tools" "- recorder: transcribing a meeting recording" "$out"
assert_contains "the tools line says to improve, not work around" "improve it and record the gap" "$out"
assert "a maintained page is not ranked as work" "0" "$(printf '%s' "$out" | grep -c '\[self·maintained\]')"
assert_contains "and does not count toward the active cap" "active 1/1" "$out"
assert "a parked page with use_for is not listed as a tool" "0" "$(printf '%s' "$out" | grep -c '^- engine:')"
assert "a maintained page is exempt from next staleness" "0" "$(printf '%s' "$out" | grep -c 're-verify')"
printf -- '---\ntype: initiative\ntitle: Idea\nassignment_kind: self\nassignment_status: planning\nnext: n.\n---\nb\n' > "$TW/initiatives/idea.md"
printf -- '---\ntype: initiative\ntitle: Quiet\nassignment_kind: self\nassignment_status: planning\nnext: n.\n---\nb\n' > "$TW/initiatives/quiet.md"
mkdir -p "$TW/journal"; printf -- '- 10:00 · idea · built the first piece\n' > "$TW/journal/$(date +%Y-%m-%d).md"
printf -- '- 10:00 · quiet · long ago\n' > "$TW/journal/2001-01-01.md"
git -C "$TW" add -A; git -C "$TW" -c user.name=t -c user.email=t@t commit -qm more
out=$(python3 "$X/board.py" "$TW")
assert_contains "a planning page with recent journal lines is flagged" "Planning but worked on (journal lines, last 7d; set active if so): idea (1)" "$out"
assert "an old journal line does not flag" "0" "$(printf '%s' "$out" | grep -c 'quiet (')"
out=$(python3 "$X/board.py" "$TW" --repo recorder)
assert_contains "the tool's repository gets its backlog" "Tool recorder (maintained): next → Warn on a silent mic." "$out"
assert_contains "with the task it serves" "use for: transcribing a meeting recording" "$out"
out=$(python3 "$CORE/bin/wiki-fm" set "$TW/initiatives/recorder.md" use_for= 2>&1); rc=$?
assert "maintained without use_for is refused" "1" "$([ $rc -ne 0 ] && echo 1 || echo 0)"
assert_contains "and says why" "required because assignment_status is maintained" "$out"
out=$(python3 "$CORE/bin/wiki-fm" set "$TW/initiatives/recorder.md" use_for="one two three four five six seven eight nine ten eleven twelve thirteen" 2>&1); rc=$?
assert "use_for over its word cap is refused" "1" "$([ $rc -ne 0 ] && echo 1 || echo 0)"
out=$(python3 "$CORE/bin/wiki-fm" set "$TW/initiatives/work.md" assignment_status=maintained 2>&1); rc=$?
assert "becoming maintained needs use_for" "1" "$([ $rc -ne 0 ] && echo 1 || echo 0)"
# The work-tracking rules moved out of core's templates into the add-on's AGENTS.md section,
# which worktrack setup writes into the wiki. (Core KNOWLEDGE.md's long "When a page is an
# initiative" definition was dropped in the split; the section carries the short form.)
assert_contains "the worktrack section defines when a page is an initiative" "an end state that spans sessions" "$(cat "$WT/templates/agents-section.md")"
assert_contains "and the statuses" "\`parked\` = stopped, reopenable" "$(cat "$WT/templates/agents-section.md")"
assert_contains "the contract tells agents to use and improve listed tools" "Use the tools the board lists" "$(cat "$WT/templates/agents-section.md")"
rm -rf "$(dirname "$TW")"

finish
