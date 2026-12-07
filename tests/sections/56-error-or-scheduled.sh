#!/usr/bin/env bash
# The lint has no warning tier. A rule refuses the commit (gate and error rules always; the only
# way past an error rule is a page named in lint_skip, which `lint.py --baseline` writes), or it
# is scheduled: a finding a date or another page's change can create with no edit to the
# page, listed by `lint.py --scheduled` for a daily job and never shown at a commit.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

ZW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$ZW" --owner Tester >/dev/null
git -C "$ZW" init -q; git -C "$ZW" config user.name t; git -C "$ZW" config user.email t@t
python3 - "$ZW" <<'PY'
import sys, os
w = sys.argv[1]
def put(rel, fm, body):
    os.makedirs(os.path.join(w, os.path.dirname(rel)), exist_ok=True)
    open(os.path.join(w, rel), "w", encoding="utf-8").write("---\n" + fm + "---\n" + body)
put("concepts/alpha.md", 'type: concept\ntitle: Alpha\nstale_after: "2020-01-01"\n', "See [beta](beta.md).\n")
put("concepts/beta.md", 'type: concept\ntitle: Beta\nstale_after: "2999-01-01"\n', "See [alpha](alpha.md).\n")
put("entities/gamma.md", 'type: entity\ntitle: Gamma\nstale_after: "2999-01-01"\n', "See [alpha](../concepts/alpha.md).\n")
with open(os.path.join(w, "concepts", "index.md"), "a", encoding="utf-8") as fh:
    fh.write("\n- [Alpha](alpha.md): a\n- [Beta](beta.md): b\n")
with open(os.path.join(w, "entities", "index.md"), "a", encoding="utf-8") as fh:
    fh.write("\n- [Gamma](gamma.md): g\n")
PY
git -C "$ZW" add -A; git -C "$ZW" commit -qm seed --no-verify
rules=$(python3 "$H/lint.py" --rules)

echo "--- the rule table: gate, error or scheduled, nothing else ---"
assert "every rule has one of the three tiers" "0" "$(printf '%s\n' "$rules" | awk '{print $2}' | grep -vcE '^(gate|error|scheduled)$')"
for gone in external missed-links no-type dead-ends nav-only wanted drift rubber-stamp type-drift yaml-parse; do
  assert "a deleted check is not a rule: $gone" "0" "$(printf '%s\n' "$rules" | grep -c "^$gone ")"
done
for s in stale collisions stale-pointers neighbors index-blurb vendor; do
  assert_contains "scheduled: $s" "scheduled" "$(printf '%s\n' "$rules" | grep "^$s ")"
done

echo "--- a commit never shows a scheduled finding ---"
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1)
assert "the stale page is not listed at a commit" "0" "$(printf '%s\n' "$out" | grep -c 'STALE concepts/alpha.md')"
assert "and the summary has no stale counter" "0" "$(printf '%s\n' "$out" | grep -c ' stale:')"

echo "--- lint.py --scheduled lists them for a job ---"
out=$(python3 "$H/lint.py" --scheduled "$ZW" 2>&1); rc=$?
assert "a completed scan exits 0 whatever it found" "0" "$rc"
assert_contains "the stale page is listed" "  STALE concepts/alpha.md (stale_after 2020-01-01 passed)" "$out"
assert_contains "the last line counts each scheduled rule" "SCHEDULED stale=1 collisions=0 stale-pointers=0 neighbors=" "$(printf '%s\n' "$out" | tail -1)"
assert "no commit rule's finding is in it" "0" "$(printf '%s\n' "$out" | grep -c 'MISSING-FIELD')"
# beta links alpha; alpha's date changes. A linker repeating the old date is a finding, a linker
# that only points at the page is not.
python3 - "$ZW" <<'PY'
import sys
w = sys.argv[1]
open(w + "/concepts/alpha.md", "a").write("The rule takes effect 2031-03-14.\n")
open(w + "/concepts/beta.md", "a").write("Alpha takes effect 2031-03-14.\n")
PY
git -C "$ZW" add -A; git -C "$ZW" commit -qm "a figure" --no-verify
python3 - "$ZW" <<'PY'
import sys
p = sys.argv[1] + "/concepts/alpha.md"; s = open(p).read()
open(p, "w").write(s.replace("2031-03-14", "2031-06-01"))
PY
git -C "$ZW" add -A; git -C "$ZW" commit -qm "the figure changes" --no-verify
out=$(python3 "$H/lint.py" --scheduled --since HEAD~1 "$ZW" 2>&1)
assert_contains "a page restating the changed figure is a finding" "NEIGHBOR concepts/beta.md links concepts/alpha.md (RESTATES" "$out"
assert "a page that only links the changed page is not" "0" "$(printf '%s\n' "$out" | grep -c '(MENTIONS)')"
assert_contains "and the count is of the lines kept" "neighbors=1 " "$(printf '%s\n' "$out" | tail -1)"
out=$(python3 "$H/lint.py" --scheduled --since HEAD "$ZW" 2>&1); rc=$?
assert "--since takes a revision" "0" "$rc"
out=$(python3 "$H/lint.py" --scheduled --since 2>&1); rc=$?
assert "--since without one is refused" "2" "$rc"

echo "--- every error rule refuses with no config; lint_skip is the one way past ---"
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "an error rule refuses with no config" "1" "$rc"
assert_contains "the verdict names the rule" "FAIL (errors: missing-fields)" "$out"
assert_contains "one ERROR line per refusing rule" "  ERROR missing-fields=1" "$out"
assert_contains "the entity with no description is named" "MISSING-FIELD entities/gamma.md" "$out"
assert "the warnings-advisory verdict no longer exists" "0" "$(printf '%s\n' "$out" | grep -c 'warnings advisory')"
setcfg() { python3 - "$ZW/wiki.config.json" "$1" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c.update(json.loads(sys.argv[2]))
for k in [k for k, v in c.items() if v is None]: del c[k]
json.dump(c, open(p, "w"), indent=2)
PY
  git -C "$ZW" add wiki.config.json
}
dropline() { python3 - "$1" "$2" <<'PY'
import sys
p = sys.argv[1]
keep = "".join(l for l in open(p) if sys.argv[2] not in l)
open(p, "w").write(keep)
PY
}
setcfg '{"lint_skip": {"missing-fields": ["entities/gamma.md"]}}'
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a lint_skip entry passes the page over" "0" "$rc"
assert "and hides its finding" "0" "$(printf '%s\n' "$out" | grep -c 'MISSING-FIELD')"
assert_contains "and the verdict is plain" "OK (no errors)" "$out"
assert_contains "and the summary does not count it" "missing-fields:0" "$out"
printf -- '---\ntype: entity\ntitle: Delta\nstale_after: "2999-01-01"\n---\nSee [alpha](../concepts/alpha.md).\n' > "$ZW/entities/delta.md"
printf -- '- [Delta](delta.md): d\n' >> "$ZW/entities/index.md"
git -C "$ZW" add -A
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a second page failing the same rule still refuses" "1" "$rc"
assert_contains "naming the new page" "MISSING-FIELD entities/delta.md" "$out"
assert "and not the skipped one" "0" "$(printf '%s\n' "$out" | grep -c 'MISSING-FIELD entities/gamma.md')"

echo "--- an entry that no longer applies is refused ---"
git -C "$ZW" rm -q -f --cached entities/delta.md; rm -f "$ZW/entities/delta.md"
dropline "$ZW/entities/index.md" delta
printf -- '---\ntype: entity\ntitle: Gamma\ndescription: fixed\nstale_after: "2999-01-01"\n---\nSee [alpha](../concepts/alpha.md).\n' > "$ZW/entities/gamma.md"
git -C "$ZW" add -A
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a listed page that was fixed refuses" "1" "$rc"
assert_contains "as SKIP-UNUSED" "  SKIP-UNUSED missing-fields entities/gamma.md" "$out"
setcfg '{"lint_skip": {"no-such-rule": ["a.md"]}}'
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "an unknown rule in lint_skip refuses" "1" "$rc"
assert_contains "as SKIP-INVALID" "  SKIP-INVALID" "$out"
setcfg '{"lint_skip": {"missed-links-added": ["concepts/alpha.md"]}}'
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a change-only rule takes no skip entry" "1" "$rc"
assert_contains "it is SKIP-INVALID too" "  SKIP-INVALID" "$out"
setcfg '{"lint_skip": null}'
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "with the fix and no skip list the lint passes" "0" "$rc"

echo "--- advisory_budgets is no longer read ---"
setcfg '{"advisory_budgets": {"orphans": 3}}'
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a non-empty advisory_budgets is refused" "1" "$rc"
assert_contains "with the CONFIG line" "  CONFIG advisory_budgets is no longer read" "$out"
setcfg '{"advisory_budgets": {}}'
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "an empty one is harmless" "0" "$rc"
setcfg '{"advisory_budgets": null}'

echo "--- --baseline writes lint_skip for today's failing pages ---"
printf -- '---\ntype: entity\ntitle: Delta\nstale_after: "2999-01-01"\n---\nSee [alpha](../concepts/alpha.md).\n' > "$ZW/entities/delta.md"
printf -- '- [Delta](delta.md): d\n' >> "$ZW/entities/index.md"
git -C "$ZW" add -A
setcfg '{"advisory_budgets": {"orphans": 3}}'
out=$(WIKI_CHECK_INDEX=1 python3 "$H/lint.py" --baseline "$ZW" 2>&1)
git -C "$ZW" add wiki.config.json   # the gate reads the staged config, so stage what --baseline wrote
assert_contains "it reports the counts" "BASELINE " "$out"
assert_contains "naming the rule" "missing-fields=1" "$out"
skip=$(python3 -c "import json,sys; c=json.load(open(sys.argv[1])); print(json.dumps(c.get('lint_skip',{}).get('missing-fields')), 'advisory_budgets' in c)" "$ZW/wiki.config.json")
assert "lint_skip lists the failing page and advisory_budgets is removed" '["entities/delta.md"] False' "$skip"
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "after --baseline the lint passes" "0" "$rc"
assert_contains "with the plain verdict" "OK (no errors)" "$out"
printf -- '---\ntype: entity\ntitle: Eps\nstale_after: "2999-01-01"\n---\nSee [alpha](../concepts/alpha.md).\n' > "$ZW/entities/eps.md"
printf -- '- [Eps](eps.md): e\n' >> "$ZW/entities/index.md"
git -C "$ZW" add -A
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "a new failing page after the baseline refuses" "1" "$rc"
assert_contains "naming it" "MISSING-FIELD entities/eps.md" "$out"
git -C "$ZW" rm -q -f --cached entities/eps.md; rm -f "$ZW/entities/eps.md"
dropline "$ZW/entities/index.md" eps
git -C "$ZW" add -A

echo "--- --baseline never guesses ---"
cp "$ZW/wiki.config.json" "$ZW/config.keep"
printf '{"content_dirs": ["handbook/"], "auto_commit": false,}\n' > "$ZW/wiki.config.json"
out=$(python3 "$H/lint.py" --baseline "$ZW" 2>&1); rc=$?
assert "a config that does not parse is refused" "2" "$rc"
assert_contains "and left as it was" '"handbook/"' "$(cat "$ZW/wiki.config.json")"
mv "$ZW/config.keep" "$ZW/wiki.config.json"

echo "--- lint_skip: paths with spaces, and the gate reads the staged list ---"
SW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$SW" >/dev/null; git -C "$SW" init -q
printf -- '---\ntype: entity\ntitle: Release Plan\nstale_after: "2099-01-01"\n---\nBody.\n' > "$SW/entities/Release Plan.md"
printf -- '- [Release Plan](<Release Plan.md>): r\n' >> "$SW/entities/index.md"
git -C "$SW" add -A
out=$(WIKI_CHECK_INDEX=1 python3 "$H/lint.py" "$SW" 2>&1)
assert "a <link with a space> resolves (no broken link)" "0" "$(printf '%s\n' "$out" | grep -c 'BROKEN LINK')"
assert "and counts as the page's incoming link" "0" "$(printf '%s\n' "$out" | grep -c '^  ORPHAN ')"
python3 "$H/lint.py" --baseline "$SW" >/dev/null
assert_contains "baseline lists a page whose path has a space, whole" '"entities/Release Plan.md"' "$(cat "$SW/wiki.config.json")"
printf -- '- [Again](Release%%20Plan.md): r\n' >> "$SW/entities/index.md"
git -C "$SW" add -A
WIKI_CHECK_INDEX=1 python3 "$H/lint.py" "$SW" >/dev/null 2>&1; rc=$?
assert "and that entry skips it; a %20 link resolves too" "0" "$rc"
cp "$SW/wiki.config.json" "$SW/staged.json"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c.pop('lint_skip'); json.dump(c, open(p,'w'))" "$SW/wiki.config.json"
git -C "$SW" add wiki.config.json
cp "$SW/staged.json" "$SW/wiki.config.json"
out=$(WIKI_CHECK_INDEX=1 python3 "$H/lint.py" "$SW" 2>&1); rc=$?
assert "at a commit an unstaged skip entry does not count: the staged config has none" "1" "$rc"
assert_contains "and the page is named" "MISSING-FIELD entities/Release Plan.md" "$out"
rm -rf "$(dirname "$SW")"

echo "--- --scheduled fails when git cannot supply its inputs ---"
out=$(python3 "$H/lint.py" --scheduled --since no-such-ref "$ZW" 2>&1); rc=$?
assert "an unknown --since revision is refused" "2" "$rc"
assert "with no clean SCHEDULED line" "0" "$(printf '%s\n' "$out" | grep -c '^SCHEDULED ')"
NR="$(mktemp -d)/plain"; python3 "$CORE/bin/wiki-scaffold" "$NR" >/dev/null
out=$(python3 "$H/lint.py" --scheduled "$NR" 2>&1); rc=$?
assert "a directory that is not a repository is refused" "2" "$rc"
rm -rf "$(dirname "$NR")"

out=$(python3 - "$CORE" <<'PY'
import re, sys
for f in ("hooks/auto-commit.py", "bin/wiki-commit"):
    s = open(sys.argv[1] + "/" + f).read()
    codes = re.search(r"CORE_CODES = \((.*?)\)", s, re.S).group(1)
    for c in ("MISSING-FIELD", "OVERSIZE", "CHAIN", "PORT-AMBIG", "PORT-DESC", "ISLAND", "NO-REVIEW-DATE"):
        if f'"{c}"' not in codes:
            print(f, c)
PY
)
assert "the save hook and wiki-commit recognise every error rule's line" "" "$out"
rm -rf "$(dirname "$ZW")"

finish
