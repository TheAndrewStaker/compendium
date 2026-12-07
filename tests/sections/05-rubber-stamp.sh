#!/usr/bin/env bash
# rubber-stamp advisory on the c3 fixture wiki: bare bumps, content edits, reviewed:, backward corrections, staged bumps, reordered keys, blank lines, the budget.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

w_at_c3
# the c3 rename moved beta.md: refresh the fixture's lint_skip so its backlog is still listed
python3 "$H/lint.py" --baseline "$W" >/dev/null
git -C "$W" add -A >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c3-baseline

echo "--- rubber-stamp advisory: a bare forward timestamp bump is flagged ---"
cat > "$W/notes/rs-flagged.md" <<'EOF'
---
type: notes
title: RS flagged page
timestamp: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-flagged page" >/dev/null 2>&1
sed -i.bak 's/^timestamp: 2026-01-01/timestamp: 2026-07-01/' "$W/notes/rs-flagged.md"
rm -f "$W/notes/rs-flagged.md.bak"
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "bump timestamp" >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert_contains "bare forward bump flagged" "RUBBER-STAMP notes/rs-flagged.md" "$rs"
# the fixture page is deliberately orphaned (the test is about rubber-stamp): list it in lint_skip
python3 "$H/lint.py" --baseline "$W" >/dev/null
git -C "$W" add -A >/dev/null 2>&1
out=$(bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "rubber-stamp is not a lint error (gate passes once the fixture backlog is listed)" "0" "$rc"
assert "and the gate output carries no rubber-stamp finding" "0" "$(printf '%s\n' "$out" | grep -ci 'RUBBER-STAMP')"

echo "--- rubber-stamp advisory: a timestamp bump WITH a content edit is not flagged ---"
cat > "$W/notes/rs-content.md" <<'EOF'
---
type: notes
title: RS content page
timestamp: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end. Original body.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-content page" >/dev/null 2>&1
cat > "$W/notes/rs-content.md" <<'EOF'
---
type: notes
title: RS content page
timestamp: 2026-07-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end. Revised body.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "revise rs-content page" >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert "content-edit bump is not flagged" "0" \
  "$(printf '%s\n' "$rs" | grep -c 'RUBBER-STAMP notes/rs-content.md')"

echo "--- rubber-stamp advisory: a reviewed:-only bump is not flagged ---"
cat > "$W/notes/rs-reviewed.md" <<'EOF'
---
type: notes
title: RS reviewed page
timestamp: 2026-01-01
reviewed: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-reviewed page" >/dev/null 2>&1
sed -i.bak 's/^reviewed: 2026-01-01/reviewed: 2026-07-01/' "$W/notes/rs-reviewed.md"
rm -f "$W/notes/rs-reviewed.md.bak"
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "re-verify rs-reviewed page" >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert "reviewed:-only bump is not flagged" "0" \
  "$(printf '%s\n' "$rs" | grep -c 'RUBBER-STAMP notes/rs-reviewed.md')"

echo "--- rubber-stamp advisory: a backward correction to match git history is not flagged ---"
cat > "$W/notes/rs-backward.md" <<'EOF'
---
type: notes
title: RS backward page
timestamp: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-backward page" >/dev/null 2>&1
sed -i.bak 's/^timestamp: 2026-01-01/timestamp: 2026-09-01/' "$W/notes/rs-backward.md"
rm -f "$W/notes/rs-backward.md.bak"
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-02-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-02-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "erroneously stamp ahead" >/dev/null 2>&1
sed -i.bak 's/^timestamp: 2026-09-01/timestamp: 2026-01-15/' "$W/notes/rs-backward.md"
rm -f "$W/notes/rs-backward.md.bak"
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-03-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-03-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "correct timestamp to match history" >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert "backward correction is not flagged" "0" \
  "$(printf '%s\n' "$rs" | grep -c 'RUBBER-STAMP notes/rs-backward.md')"

echo "--- rubber-stamp advisory: staged (uncommitted) forward bump is flagged too ---"
cat > "$W/notes/rs-staged.md" <<'EOF'
---
type: notes
title: RS staged page
timestamp: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-staged page" >/dev/null 2>&1
sed -i.bak 's/^timestamp: 2026-01-01/timestamp: 2026-07-01/' "$W/notes/rs-staged.md"
rm -f "$W/notes/rs-staged.md.bak"
git -C "$W" add -A >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert_contains "staged forward bump flagged" "RUBBER-STAMP notes/rs-staged.md" "$rs"
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "bump timestamp (staged test)" >/dev/null 2>&1

echo "--- rubber-stamp advisory: reordered frontmatter cannot hide the bump ---"
cat > "$W/notes/rs-reorder.md" <<'EOF'
---
type: notes
title: RS reorder page
timestamp: 2026-01-01
reviewed: 2026-01-02
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-reorder page" >/dev/null 2>&1
cat > "$W/notes/rs-reorder.md" <<'EOF'
---
type: notes
title: RS reorder page
reviewed: 2026-01-02
timestamp: 2026-07-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "bump with reordered keys" >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert_contains "reordered-key bump flagged" "RUBBER-STAMP notes/rs-reorder.md" "$rs"

echo "--- rubber-stamp advisory: an inserted blank line cannot hide the bump ---"
cat > "$W/notes/rs-blank.md" <<'EOF'
---
type: notes
title: RS blank page
timestamp: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-01-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-01-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "add rs-blank page" >/dev/null 2>&1
cat > "$W/notes/rs-blank.md" <<'EOF'
---
type: notes
title: RS blank page

timestamp: 2026-07-01
synthesized_from: ../sources/beta-src.md
---
Links [alpha](../entities/alpha.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
GIT_AUTHOR_DATE="2026-07-01 12:00:00 +0000" GIT_COMMITTER_DATE="2026-07-01 12:00:00 +0000" \
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm "bump with inserted blank" >/dev/null 2>&1
rs=$(python3 "$H/rubber-stamp.py" "$W")
assert_contains "blank-line bump flagged" "RUBBER-STAMP notes/rs-blank.md" "$rs"

echo "--- lint no longer runs rubber-stamp (a date bump proves nothing either way) ---"
assert "lint --rules does not list it" "0" "$(python3 "$H/lint.py" --rules | grep -c '^rubber-stamp')"
git -C "$W" rm -qf notes/rs-flagged.md notes/rs-content.md notes/rs-reviewed.md \
  notes/rs-backward.md notes/rs-staged.md notes/rs-reorder.md notes/rs-blank.md \
  >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm "clean up rubber-stamp fixtures" \
  >/dev/null 2>&1

finish
