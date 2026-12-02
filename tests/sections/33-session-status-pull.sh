#!/usr/bin/env bash
# session-status.sh: a stalled pull is bounded. This asserts a wall-clock bound (5s), so it
# runs alone after the parallel batch: under a full -j load session-status itself can take
# longer than that, which would measure the machine, not the timeout.
# test-run: serial
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- session-status.sh: a stalled pull is bounded, not a session-start hang ---"
# A stalled remote must not hang session start. The remote is an ssh URL whose "ssh"
# (GIT_SSH_COMMAND, run by git for every caller, bash or Python, on every platform) sleeps far
# past the timeout and then leaves a marker. session-status must return promptly, warn, and kill
# the whole pull (git and its transport helper), so the marker never appears.
MARK="$(mktemp -d)"
br=$(git -C "$W" rev-parse --abbrev-ref HEAD)
git -C "$W" remote add origin ssh://stall.invalid/wiki.git >/dev/null 2>&1
git -C "$W" update-ref "refs/remotes/origin/$br" "$(git -C "$W" rev-parse HEAD)" >/dev/null 2>&1
git -C "$W" branch --set-upstream-to="origin/$br" "$br" >/dev/null 2>&1
start=$(date +%s)
out=$(WIKI_ROOT="$W" WIKI_PULL_TIMEOUT=2 GIT_SSH_COMMAND="sleep 6; touch '$MARK/pull-completed'; false"   bash "$H/session-status.sh" 2>&1)
elapsed=$(( $(date +%s) - start ))
assert "session-status returns well before the stalled pull would finish" "yes" "$([ "$elapsed" -le 5 ] && echo yes || echo no)"
assert_contains "session-status warns about the stalled pull" "exceeded" "$out"
# Wait until the stall would have finished, so a surviving helper would have left its marker.
while [ $(( $(date +%s) - start )) -lt 8 ]; do sleep 1; done
assert "the timed-out pull (helper included) cannot finish later" "no" "$([ -e "$MARK/pull-completed" ] && echo yes || echo no)"
git -C "$W" remote remove origin >/dev/null 2>&1
rm -rf "$MARK"

finish
