#!/usr/bin/env bash
# timestamp-drift advisories on the c3 fixture wiki.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

w_at_c3
# the c3 rename moved beta.md: refresh the fixture's lint_skip so its backlog is still listed
python3 "$H/lint.py" --baseline "$W" >/dev/null
git -C "$W" add -A >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c3-baseline

# (The STATE.md Inbox soft-cap advisory, inbox-check.py, was removed in the core/worktrack split.)
echo "--- timestamp-drift advisory (disabled by default) ---"
cat > "$W/notes/drifted.md" <<'EOF'
---
type: notes
title: Drifted page
timestamp: 2020-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-06-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-06-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add drifted page" >/dev/null 2>&1
drift=$(python3 "$H/timestamp-drift.py" "$W")
assert "timestamp-drift disabled by default" "DRIFT=0" "$drift"

echo "--- timestamp-drift advisory: a drifted page is flagged when enabled ---"
python3 - "$W" <<'PY'
import json, sys
p = sys.argv[1] + "/wiki.config.json"
c = json.load(open(p)); c["timestamp_drift_days"] = 7
json.dump(c, open(p, "w"), indent=2)
PY
drift=$(python3 "$H/timestamp-drift.py" "$W")
assert_contains "drifted page flagged" "DRIFT notes/drifted.md" "$drift"
# the fixture page is deliberately orphaned (the test is about timestamp-drift): list it in lint_skip
python3 "$H/lint.py" --baseline "$W" >/dev/null
git -C "$W" add -A >/dev/null 2>&1
out=$(bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "timestamp-drift is not a lint error (gate passes once the fixture backlog is listed)" "0" "$rc"
assert "and the gate output carries no timestamp-drift finding" "0" "$(printf '%s\n' "$out" | grep -ci 'DRIFT')"

echo "--- timestamp-drift advisory: exempt-only commits after baseline are ignored ---"
cat > "$W/notes/exempt-example.md" <<'EOF'
---
type: notes
title: Exempt example page
timestamp: 2026-01-05
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-05 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-05 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add exempt example page" >/dev/null 2>&1
echo "trailing autosave edit" >> "$W/notes/exempt-example.md"
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "session auto-save: bump" >/dev/null 2>&1
drift=$(python3 "$H/timestamp-drift.py" "$W")
assert "exempt-only-edited page is not flagged" "0" "$(printf '%s\n' "$drift" | grep -c 'DRIFT notes/exempt-example.md')"
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"
git -C "$W" rm -qf notes/drifted.md notes/exempt-example.md >/dev/null 2>&1

finish
