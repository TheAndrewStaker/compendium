#!/usr/bin/env bash
# session-status.sh: a stalled pull is bounded. This asserts a wall-clock bound (8s), so it
# runs alone after the parallel batch: under a full -j load session-status itself can take
# longer than that, which would measure the machine, not the timeout.
# test-run: serial
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- session-status.sh: a stalled pull is bounded, not a session-start hang ---"
# A stalled remote must not hang session start. Fake `git` on PATH so the `pull` subcommand
# sleeps far past the timeout while every other git call passes through untouched, then confirm
# session-status.sh still returns promptly and warns instead of blocking.
FAKEBIN="$(mktemp -d)"
REAL_GIT="$(command -v git)"
cat > "$FAKEBIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "pull" ]; then sleep 10; touch "$FAKEBIN/pull-completed"; exit 0; fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAKEBIN/git"
br=$(git -C "$W" rev-parse --abbrev-ref HEAD)
git -C "$W" remote add origin file:///nonexistent-origin-for-test >/dev/null 2>&1
git -C "$W" update-ref "refs/remotes/origin/$br" "$(git -C "$W" rev-parse HEAD)" >/dev/null 2>&1
git -C "$W" branch --set-upstream-to="origin/$br" "$br" >/dev/null 2>&1
start=$(date +%s)
out=$(WIKI_ROOT="$W" WIKI_PULL_TIMEOUT=2 PATH="$(pathdir "$FAKEBIN"):$PATH" bash "$H/session-status.sh" 2>&1)
elapsed=$(( $(date +%s) - start ))
assert "session-status returns well before the stalled pull would finish" "yes" "$([ "$elapsed" -le 8 ] && echo yes || echo no)"
assert_contains "session-status warns about the stalled pull" "exceeded" "$out"
sleep 1
assert "timed-out pull cannot later mutate the wiki" "no" "$([ -e "$FAKEBIN/pull-completed" ] && echo yes || echo no)"
git -C "$W" remote remove origin >/dev/null 2>&1
rm -rf "$FAKEBIN"

finish
