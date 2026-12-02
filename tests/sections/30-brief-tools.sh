#!/usr/bin/env bash
# wiki-brief-facts bindings/worktrees/staleness; unranked statuses on the board.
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

echo "--- board: unranked statuses, planning pages being worked on, initiative definition ---"
TW="$(mktemp -d)/wiki"; mkdir -p "$TW/initiatives" "$TW/journal"
printf '{"initiative_schema": {"assignment_kind": ["self"], "assignment_status": ["planning", "active", "steady", "parked", "done"], "active_max": 1, "next_stale_days": 14, "unranked_statuses": ["steady"]}}
' > "$TW/wiki.config.json"
printf -- '---
type: initiative
title: Work
assignment_kind: self
assignment_status: active
next: Ship it.
---
b
' > "$TW/initiatives/work.md"
printf -- '---
type: initiative
title: Keeper
assignment_kind: self
assignment_status: steady
next: Keep going.
next_set: 2001-01-01
repos: [keeper]
timestamp: 2001-01-01
---
b
' > "$TW/initiatives/keeper.md"
printf -- '---
type: initiative
title: Idea
assignment_kind: self
assignment_status: planning
next: n.
---
b
' > "$TW/initiatives/idea.md"
printf -- '---
type: initiative
title: Quiet
assignment_kind: self
assignment_status: planning
next: n.
---
b
' > "$TW/initiatives/quiet.md"
printf -- '- 10:00 · idea · built the first piece
' > "$TW/journal/$(date +%Y-%m-%d).md"
printf -- '- 10:00 · quiet · long ago
' > "$TW/journal/2001-01-01.md"
wt_enable "$TW"
git -C "$TW" init -q; git -C "$TW" add -A; git -C "$TW" -c user.name=t -c user.email=t@t commit -qm init
out=$(python3 "$X/board.py" "$TW")
assert "an unranked status is not ranked" "0" "$(printf '%s' "$out" | grep -c '\[self·steady\]')"
assert_contains "and does not count toward the active cap" "active 1/1" "$out"
assert "and is exempt from next staleness" "0" "$(printf '%s' "$out" | grep -c 're-verify')"
assert_contains "a planning page with recent journal lines is flagged" "Planning but worked on (journal lines, last 7d; set active if so): idea (1)" "$out"
assert "an old journal line does not flag" "0" "$(printf '%s' "$out" | grep -c 'quiet (')"
out=$(python3 "$X/board.py" "$TW" --repo keeper)
assert_contains "an unranked page still resumes in its repository" "Resume keeper (steady): next → Keep going." "$out"
out=$(python3 "$X/worktrack-status.py" "$TW" 2>&1)
assert "an unranked page is never called stale at session start" "0" "$(printf '%s' "$out" | grep -c 'keeper')"
# The work-tracking rules moved out of core's templates into the add-on's AGENTS.md section,
# which worktrack setup writes into the wiki.
assert_contains "the worktrack section defines when a page is an initiative" "an end state that spans sessions" "$(cat "$WT/templates/agents-section.md")"
assert_contains "and the statuses" "\`parked\` = stopped, reopenable" "$(cat "$WT/templates/agents-section.md")"
assert_contains "and unranked statuses" "unranked_statuses" "$(cat "$WT/templates/agents-section.md")"
rm -rf "$(dirname "$TW")"

finish
