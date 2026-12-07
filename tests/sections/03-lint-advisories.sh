#!/usr/bin/env bash
# lint-core advisories on the c3 fixture wiki: per-type required fields, dead ends, supersede hygiene, wanted pages, shared alias parsing.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

w_at_c3
# the c3 rename moved beta.md: refresh the fixture's lint_skip so its backlog is still listed
python3 "$H/lint.py" --baseline "$W" >/dev/null
git -C "$W" add -A >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c3-baseline

echo "--- per-type required fields + dead ends + supersede hygiene ---"
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "notes page missing synthesized_from flagged" "MISSING-FIELD notes/orphan.md" "$core"
assert_contains "entity missing description flagged" "MISSING-FIELD entities/alpha.md" "$core"
assert_contains "linkless page is a dead end" "DEADEND notes/orphan.md" "$core"
assert "linked page is not a dead end" "0" "$(printf '%s\n' "$core" | grep -c 'DEADEND entities/alpha.md')"
echo '{"type_requirements": {}}' > "$W/wiki.config.json"
core=$(python3 "$H/lint-core.py" "$W")
assert "type_requirements config seam empties the check" "0" "$(printf '%s\n' "$core" | grep -c 'MISSING-FIELD')"
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"   # back to the fixture config (its lint_skip backlog)
mkdir -p "$W/archive"
cat > "$W/archive/older-widget.md" <<'EOF'
---
type: archive
title: Older widget notes
---
Status: Superseded
Superseded by [old widget notes](old-widget.md).
EOF
cat > "$W/archive/old-widget.md" <<'EOF'
---
type: archive
title: Old widget notes
---
Status: Superseded
Superseded by [Beta Concept](../concepts/beta-renamed.md); see also [older](older-widget.md).
EOF
cat > "$W/notes/pointer.md" <<'EOF'
---
type: notes
title: Pointer note
synthesized_from: ../sources/beta-src.md
---
Still cites [old widget notes](../archive/old-widget.md).
EOF
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "live link to superseded page flagged" "STALE-POINTER notes/pointer.md" "$core"
assert_contains "superseded chain flagged" "CHAIN archive/old-widget.md -> archive/older-widget.md" "$core"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "a superseded chain refuses the gate (error rule)" "1" "$rc"
assert_contains "and the verdict names the chains rule" "ERROR chains=" "$out"
assert_contains "and the finding line is printed" "CHAIN archive/old-widget.md -> archive/older-widget.md" "$out"
git -C "$W" rm -qf archive/older-widget.md archive/old-widget.md notes/pointer.md >/dev/null 2>&1

echo "--- naming a superseded page is fine when the successor is linked too ---"
mkdir -p "$W/concepts"
printf -- '---\ntype: concept\ntitle: Old way\nsuperseded_by: new-way.md\nstatus: deprecated\n---\nOld.\n' > "$W/concepts/old-way.md"
printf -- '---\ntype: concept\ntitle: New way\n---\nWhat this supersedes: [the old way](old-way.md).\n' > "$W/concepts/new-way.md"
printf -- '---\ntype: concept\ntitle: Both\n---\n[The retracted page](old-way.md), superseded by [the new way](new-way.md).\n' > "$W/concepts/both.md"
printf -- '---\ntype: concept\ntitle: Only old\n---\nSee [the old way](old-way.md).\n' > "$W/concepts/only-old.md"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert "the successor naming what it replaces is not flagged" "0" "$(printf '%s\n' "$core" | grep -c 'STALE-POINTER concepts/new-way.md')"
assert "a page that also links the successor is not flagged" "0" "$(printf '%s\n' "$core" | grep -c 'STALE-POINTER concepts/both.md')"
assert_contains "a page linking only the superseded page still is" "STALE-POINTER concepts/only-old.md -> concepts/old-way.md" "$core"
git -C "$W" rm -qf concepts/old-way.md concepts/new-way.md concepts/both.md concepts/only-old.md >/dev/null 2>&1

echo "--- wanted-pages red-link ranking ---"
cat > "$W/notes/wishlist.md" <<'EOF'
---
type: notes
title: Wishlist note
synthesized_from: ../sources/beta-src.md
---
We keep citing [[Gadget Spec]] and again [[Gadget Spec]], plus [[Alpha System]].
Links [Beta Concept](../concepts/beta-renamed.md) so it is not a dead end.
EOF
git -C "$W" add -A >/dev/null 2>&1
wanted=$(python3 "$H/wanted-pages.py" "$W")
assert_contains "unresolved wikilink ranked with count" "WANTED [[gadget spec]] (2 mentions" "$wanted"
assert "wikilink matching an existing title is resolved" "0" "$(printf '%s\n' "$wanted" | grep -c 'alpha system')"
mkdir -p "$W/journal"
printf -- '---\ntype: notes\ntitle: Log\n---\nShipped the [[image marker]] change.\n' > "$W/journal/2020-01-02.md"
git -C "$W" add -A >/dev/null 2>&1
assert_contains "a wikilink in a log is wanted by default" "WANTED [[image marker]]" "$(python3 "$H/wanted-pages.py" "$W")"
printf '{"wanted_exempt_dirs": ["journal/"]}' > "$W/wiki.config.json"
wanted_ex=$(python3 "$H/wanted-pages.py" "$W")
assert "wanted_exempt_dirs skips that directory" "0" "$(printf '%s\n' "$wanted_ex" | grep -c 'image marker')"
assert_contains "exemption does not suppress other directories" "WANTED [[gadget spec]]" "$wanted_ex"
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"   # back to the fixture config (its lint_skip backlog)
git -C "$W" rm -qf journal/2020-01-02.md >/dev/null 2>&1
git -C "$W" rm -qf notes/wishlist.md >/dev/null 2>&1

echo "--- shared alias parsing + fenced supersede example (review fixes) ---"
cat > "$W/concepts/gizmo.md" <<'EOF'
---
type: concept
title: Gizmo Framework
aliases:
  - The Gizmo
  - gizmo-fw
---
Outgoing: [alpha](../entities/alpha.md).
EOF
cat > "$W/notes/gizmo-note.md" <<'EOF'
---
type: notes
title: Gizmo note
synthesized_from: ../sources/beta-src.md
---
Mentions [[The Gizmo|the framework]] and [[gizmo-fw]] and [[Missing Thing]].
Links [alpha](../entities/alpha.md).
EOF
git -C "$W" add -A >/dev/null 2>&1
wanted=$(python3 "$H/wanted-pages.py" "$W")
assert "block alias resolves a display wikilink" "0" "$(printf '%s\n' "$wanted" | grep -c 'the gizmo')"
assert "block alias resolves a plain wikilink" "0" "$(printf '%s\n' "$wanted" | grep -c 'gizmo fw')"
assert_contains "unknown name still wanted" "WANTED [[missing thing]]" "$wanted"
assert_contains "a [[link]] to an existing page is reported as WIKILINK" \
  "WIKILINK notes/gizmo-note.md [[gizmo-fw]] names an existing page; write it as a relative link: (../concepts/gizmo.md)" "$wanted"
assert_contains "the count is on the summary line" "WIKILINKS=2" "$wanted"
assert "a [[link]] to a missing page is never a WIKILINK" "0" "$(printf '%s\n' "$wanted" | grep -c 'WIKILINK.*Missing Thing')"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "a wikilink to an existing page refuses the gate (error rule)" "1" "$rc"
assert_contains "and the verdict names the wikilinks rule" "ERROR wikilinks=" "$out"
assert_contains "and names the page and the fix" "WIKILINK notes/gizmo-note.md [[gizmo-fw]]" "$out"
cat > "$W/concepts/gizmo2.md" <<'EOF'
---
type: concept
title: Gizmo Two
aliases: [Gizmo Framework]
---
Body. [alpha](../entities/alpha.md).
EOF
cat > "$W/notes/docsup.md" <<'EOF'
---
type: notes
title: Supersede convention doc
synthesized_from: ../sources/beta-src.md
---
The convention, as an example:
```
Status: Superseded
```
See [alpha](../entities/alpha.md).
EOF
cat > "$W/notes/docsup-linker.md" <<'EOF'
---
type: notes
title: Linker note
synthesized_from: ../sources/beta-src.md
---
Cites the [convention doc](docsup.md).
EOF
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "alias-vs-title collision flagged" 'COLLISION "Gizmo Framework"' "$core"
assert "fenced supersede example is not a superseded page" "0" "$(printf '%s\n' "$core" | grep -c 'STALE-POINTER notes/docsup-linker.md')"
git -C "$W" rm -qf concepts/gizmo.md concepts/gizmo2.md notes/gizmo-note.md notes/docsup.md notes/docsup-linker.md >/dev/null 2>&1

echo "--- a manual lint names the pages it could not see yet (untracked) ---"
printf -- '---\ntype: concept\ntitle: Fresh: colon\n---\nNew.\n' > "$W/concepts/fresh.md"
out=$(bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "an untracked page does not fail the manual lint" "0" "$rc"
assert_contains "but it is named, not hidden under OK" "NOT-YET-CHECKED concepts/fresh.md" "$out"
assert_contains "and the verdict says so" "new page(s) not checked until staged" "$out"
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$W" 2>&1)
assert "the commit gate does not print it" "0" "$(printf '%s\n' "$out" | grep -c NOT-YET-CHECKED)"
rm -f "$W/concepts/fresh.md"

finish
