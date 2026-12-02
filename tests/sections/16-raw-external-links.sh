#!/usr/bin/env bash
# raw-layer links, links leaving the wiki, gitignored targets, on the c3 fixture wiki.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

w_at_c3

echo "--- the raw layer is not link-gated ---"
# a captured web page carries origin-relative asset paths that do not exist here, and the
# staging contract forbids editing it, so gating those would be an unfixable hard failure.
printf -- '# Captured\n\n![slide](/images/talks/x/slide-01.webp?123)\n[more](/assets/deck.pdf)\n' \
  > "$W/sources/captured.md"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "raw-layer links do not break the gate" "broken=0" "$core"
assert "no BROKEN LINK is reported against sources/" "0" \
  "$(printf '%s\n' "$core" | grep -c 'BROKEN LINK sources/')"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "the gate still passes with a captured page present" "0" "$?"
# a real page with the same bad link must still fail
printf -- '---\ntype: notes\ntitle: n\n---\n[slide](/images/talks/x/slide-01.webp)\n' > "$W/notes/badlink.md"
git -C "$W" add -A >/dev/null 2>&1
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "a wiki page with the same broken link still fails" "1" "$?"
git -C "$W" rm -qf notes/badlink.md sources/captured.md >/dev/null 2>&1

echo "--- links that leave the wiki are counted, never gated ---"
# The target belongs to another repo, so whether it resolves depends on that repo's
# checked-out branch, or on whether this machine cloned it at all. A gate that reads it
# gives the same commit different verdicts on different machines.
SIB="$(dirname "$W")/sibling"
printf -- '---\ntype: notes\ntitle: ext\n---\nSee [the sibling doc](../../sibling/doc.md).\n' \
  > "$W/notes/extlink.md"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "an absent cross-repo target is not a broken link" "broken=0" "$core"
assert_contains "it is counted as a link leaving the wiki" "external=1" "$core"
assert_contains "and as one this filesystem cannot answer for" "extmissing=1" "$core"
assert_contains "the advisory names the target" \
  "EXTERNAL notes/extlink.md -> ../../sibling/doc.md" "$core"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "the gate passes with the sibling absent" "0" "$?"
# the raw layer stays out of the count entirely, as it does for broken links
printf -- '# Captured\n\n[up and out](../../elsewhere/x.md)\n' > "$W/sources/escaping.md"
git -C "$W" add -A >/dev/null 2>&1
assert_contains "a raw-layer page adds no external count" "external=1" \
  "$(python3 "$H/lint-core.py" "$W")"
git -C "$W" rm -qf sources/escaping.md >/dev/null 2>&1

mkdir -p "$SIB"; printf 'doc\n' > "$SIB/doc.md"
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "the count is the same once the sibling exists" "external=1" "$core"
assert_contains "and nothing is reported unverifiable" "extmissing=0" "$core"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "the gate passes with the sibling present" "0" "$?"
rm -rf "$SIB"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "the verdict does not move when the sibling disappears" "0" "$?"

# a wiki whose siblings are always present can opt the gate back in
printf '{"advisory_budgets":{"external_missing":0}}\n' > "$W/wiki.config.json"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "advisory_budgets.external_missing re-arms the gate" "1" "$?"
rm "$W/wiki.config.json"

# and the gate on the wiki's own links is untouched
printf -- '---\ntype: notes\ntitle: n\n---\n[gone](../concepts/missing.md)\n' > "$W/notes/badlink.md"
git -C "$W" add -A >/dev/null 2>&1
assert_contains "a link inside the wiki still breaks the gate" "broken=1" \
  "$(python3 "$H/lint-core.py" "$W")"
git -C "$W" rm -qf notes/badlink.md notes/extlink.md >/dev/null 2>&1

echo "--- a target git is set to ignore is not a target the wiki has ---"
# The mirror image of the case above: present in the author's working tree, absent from every
# clone, and invisible to search and the graph, both of which are built from git ls-files.
mkdir -p "$W/teamdocs"
printf -- '---\ntype: notes\ntitle: local only\n---\nlocal\n' > "$W/teamdocs/local.md"
printf -- '---\ntype: notes\ntitle: cites\n---\nSee [the local doc](../teamdocs/local.md).\n' \
  > "$W/notes/cites-ignored.md"
git -C "$W" add -A notes >/dev/null 2>&1
# a target that is merely NEW is not the defect: the next commit picks it up
assert_contains "a target that is only uncommitted is not reported" "ignored=0" \
  "$(python3 "$H/lint-core.py" "$W")"
printf 'teamdocs/\n' >> "$W/.gitignore"
git -C "$W" add -A >/dev/null 2>&1
core=$(python3 "$H/lint-core.py" "$W")
assert_contains "an ignored target is not counted as broken" "broken=0" "$core"
assert_contains "it is counted as an ignored target" "ignored=1" "$core"
assert_contains "the advisory names the link" \
  "IGNORED-TARGET notes/cites-ignored.md -> ../teamdocs/local.md" "$core"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "ignored targets stay advisory by default" "0" "$?"
printf '{"advisory_budgets":{"ignored_targets":0}}\n' > "$W/wiki.config.json"
bash "$H/lint.sh" "$W" >/dev/null 2>&1
assert "advisory_budgets.ignored_targets gates it" "1" "$?"
rm "$W/wiki.config.json"
# un-ignoring the target clears it, which is the whole remedy
git -C "$W" rm -qf --cached .gitignore >/dev/null 2>&1; rm -f "$W/.gitignore"
git -C "$W" add -A >/dev/null 2>&1
assert_contains "un-ignoring the target clears the finding" "ignored=0" \
  "$(python3 "$H/lint-core.py" "$W")"
git -C "$W" rm -qrf notes/cites-ignored.md teamdocs >/dev/null 2>&1

finish
