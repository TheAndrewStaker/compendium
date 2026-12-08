#!/usr/bin/env bash
# Reflect's three lanes (plan V6): edits a primary source settles are applied after one "go";
# questions about the owner's current state are asked, never guessed; the rest stay checkbox
# proposals. The deterministic part is hooks/reflect-log-check.py: an applied or holds item must
# name its evidence, and a wiki page is never evidence. The negative control is the real failure
# it exists for: the 2026-12-04 home-wiki pass applied two clock claims "confirmed" from a stale
# rig snapshot page.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

LW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$LW" --owner Tester >/dev/null
git -C "$LW" init -q; git -C "$LW" config user.name t; git -C "$LW" config user.email t@t
git -C "$LW" add -A; git -C "$LW" commit -qm base --no-verify
CHK="python3 $H/reflect-log-check.py"
log() { printf '%s\n' "$@" > "$LW/analyses/reflection-2026-12-05.md"; }
L="$LW/analyses/reflection-2026-12-05.md"

echo "--- primary evidence passes ---"
log '# Reflection' '## Applied from sources' \
  '- [ ] entities/rc.md: "boss-rc remains open" -> "shipped 0.6.0" evidence: `C:/dev/tools/packages/boss-rc/package.json:3`' \
  '- [ ] notes/x.md: source path -> new path evidence: https://code.claude.com/docs/en/hooks' \
  '- [ ] entities/m.md: device table evidence: 4d237bb' \
  '- [ ] notes/s.md: staged source evidence: sources/2026-12-01-readme.md' \
  '## Checked, still holds' \
  '- [ ] concepts/c.md "claim" evidence: https://example.org/spec' \
  '- [ ] record all of these as verified'
out=$($CHK "$L" "$LW"); rc=$?
assert "a repo file, a URL, a commit and a staged source are evidence" "0" "$rc"
assert_contains "counted: 5 items (the batch box is not one)" "REFLECT_EVIDENCE=0/5" "$out"

echo "--- negative control: a wiki page as the evidence for a current-state claim ---"
log '# Reflection' '## Applied from sources' \
  '- [ ] entities/am4.md: "slaves to the RC-505 clock" -> "slaves to the Circuit Tracks clock" (confirmed, wiki) evidence: entities/rig-current.md:12' \
  '## Questions for the owner' \
  '1. The wiki says the Circuit Tracks is clock master since 2026-07-22. Still true?' \
  '## Proposals' \
  '- [ ] entities/am4.md: retitle (no evidence needed: the owner ticks it)'
out=$($CHK "$L" "$LW"); rc=$?
assert "a wiki page as evidence fails the check" "1" "$rc"
assert_contains "and says why" "a wiki page is not evidence" "$out"
assert_contains "only the applied item is checked" "REFLECT_EVIDENCE=1/1" "$out"
log '# Reflection' '## Applied from sources' \
  "- [ ] entities/am4.md: clock evidence: $LW/entities/rig-current.md"
assert "an absolute path into the wiki is still a wiki page" "1" "$($CHK "$L" "$LW" >/dev/null; echo $?)"
log '# Reflection' '## Checked, still holds' '- [ ] concepts/c.md "claim" (nothing contradicts it)'
out=$($CHK "$L" "$LW"); rc=$?
assert "a holds item with no evidence fails" "1" "$rc"
assert_contains "naming the gap" "no \`evidence:\`" "$out"
log '# Reflection' '## Checked, still holds' '- [ ] concepts/c.md evidence: STATE.md'
assert "a root landmark page is not evidence either" "1" "$($CHK "$L" "$LW" >/dev/null; echo $?)"
log '# Reflection' '## Checked, still holds' '- concepts/c.md "claim" evidence: concepts/other.md'
assert "a plain holds line (no checkbox) is checked too" "1" "$($CHK "$L" "$LW" >/dev/null; echo $?)"

echo "--- the applied lane is one commit; reverting it restores the tree byte for byte ---"
printf -- '---\ntype: concept\ntitle: C\ndescription: A test page.\n---\nOld claim.\n' > "$LW/concepts/c.md"
printf -- '- [C](c.md)\n' >> "$LW/concepts/index.md"
git -C "$LW" add -A; git -C "$LW" commit -qm page --no-verify
before=$(git -C "$LW" rev-parse HEAD^{tree})
printf -- '---\ntype: concept\ntitle: C\ndescription: A test page.\n---\nNew claim.\n' > "$LW/concepts/c.md"
git -C "$LW" commit -qam "Reflect 2026-12-05: 1 source-settled edits" --no-verify
git -C "$LW" revert --no-edit HEAD >/dev/null
assert "git revert of the lane's commit restores the tree" "$before" "$(git -C "$LW" rev-parse HEAD^{tree})"
rm -rf "$(dirname "$LW")"

echo "--- the skill text ---"
R=$(cat "$CORE/skills/reflect/SKILL.md")
assert_contains "three lanes, first match wins" "the first rule that matches wins" "$R"
assert_contains "owner state is asked, never applied" "could it be false tomorrow" "$R"
assert_contains "a wiki page is never evidence" "A wiki page is never the evidence" "$R"
assert_contains "the log's headings" "## Questions for the owner" "$R"
assert_contains "at most 3 questions" "at most 3 per pass" "$R"
assert_contains "the evidence check runs before commit" "reflect-log-check.py" "$R"
assert_contains "the go comes before the edits (Stop hook pushes)" "the \"go\" comes before the edits are written" "$R"
assert_contains "the applied lane is its own commit, with the undo" "git revert <id>" "$R"
assert_contains "a page vs its own source is a correction, not a contradiction" "disagrees with its own primary source" "$R"
assert_contains "an answer lands on one home page" "An answer lands on the fact's home page only" "$R"
assert_contains "non-interactive runs never guess" "nothing is guessed" "$R"
assert_contains "holds ride on the go, never ticked one by one" "never asked to tick them one by one" "$R"
assert_contains "a question says what the thing is and when" "Say what the thing is and when it happened" "$R"
assert_contains "\"I don't know what this is\" is an answer" "I don't know what this is" "$R"
assert_contains "proposals in plain words, never by kind alone" "Never present a proposal by its finding kind" "$R"

assert_contains "two pages disagreeing about a plan or the owner's state is one question naming both" "a question that quotes both pages" "$R"
assert_contains "a contradiction asked as a question still carries its classification" "keeps its classification on the question, and it is not also a proposal" "$R"
assert_contains "a link backed only by its sentence is a proposal (the check refuses a wiki page)" "the quoted sentence alone is a wiki page" "$R"
assert_contains "a dated record keeps a superseded claim and gets a dated note" "a dated note after it" "$R"
assert_contains "a nav-only link may land on a page outside the scope" "even when that page is outside the scope" "$R"
assert_contains "a nav-only page holds only once its link is applied (not proposed, not struck)" "holds only once that link is applied" "$R"
assert_contains "Phase B keeps a dated record's claim too" "on a dated record, keep the claim" "$R"
assert_contains "an answer does not overwrite a dated record's statement" "a dated record keeps its statement and gets the pointer" "$R"
assert_contains "a fact about files on this machine is checked, not asked" "is checked, not asked" "$R"
assert_contains "each lane is committed before the next is written" "writing the next lane's: another session's Stop hook" "$R"
assert_contains "a lane taken by another session's auto-save is reported, not hidden" "the hook took the edits, or some of them" "$R"
assert_contains "a local check is cited by absolute path (the check reads ../x as a wiki path)" "cited by absolute path" "$R"
assert_contains "a nav-only link is routed like any link" "the finding is routed by the lane rules like any link" "$R"

finish
