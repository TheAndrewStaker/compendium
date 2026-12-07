#!/usr/bin/env bash
# The lint has no warning tier. A rule refuses the commit (gate always; error once the wiki's
# advisory_budgets gives it a limit, which `lint.py --baseline` does for every error rule), or
# it is scheduled: a finding a date or another page's change can create with no edit to the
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

echo "--- an error rule prints without a limit, refuses with one ---"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']={}; json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json"
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert_contains "the entity with no description is named" "MISSING-FIELD entities/gamma.md" "$out"
assert "with no limit it does not refuse" "0" "$rc"
assert_contains "and the verdict says warnings remain" "warnings advisory" "$out"

echo "--- --baseline gives every error rule a limit: today's count ---"
out=$(python3 "$H/lint.py" --baseline "$ZW" 2>&1)
assert_contains "the backlog is recorded" "missing_fields=1" "$out"
assert_contains "a clean rule gets 0" "orphan=0" "$out"
left=$(python3 - "$ZW/wiki.config.json" "$H" <<'PY'
import json, sys, importlib.util
spec = importlib.util.spec_from_file_location("lint", sys.argv[2] + "/lint.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
b = json.load(open(sys.argv[1]))["advisory_budgets"]
print(len(set(m.BUDGETS) - set(b)))
PY
)
assert "no error rule is left without a limit" "0" "$left"
out=$(bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "the recorded backlog does not refuse" "0" "$rc"
assert_contains "and the verdict is plain: no warnings exist" "OK (no errors)" "$out"
printf -- '---\ntype: entity\ntitle: Delta\nstale_after: "2999-01-01"\n---\nSee [alpha](../concepts/alpha.md).\n' > "$ZW/entities/delta.md"
printf -- '- [Delta](delta.md): d\n' >> "$ZW/entities/index.md"
git -C "$ZW" add -A
out=$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1); rc=$?
assert "one new instance over the baseline refuses" "1" "$rc"
assert_contains "naming the limit" "BUDGET missing_fields=2 limit=1" "$out"
assert_contains "and the pages" "MISSING-FIELD entities/delta.md" "$out"

echo "--- --baseline never loosens, never guesses ---"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']={'missing_fields': 0}; json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json"
python3 "$H/lint.py" --baseline "$ZW" >/dev/null 2>&1
assert "a limit already set is kept, though today's count is higher" "0" "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['advisory_budgets']['missing_fields'])" "$ZW/wiki.config.json")"
printf -- '---\ntitle: No Type\n---\nSee [alpha](alpha.md).\n' > "$ZW/concepts/untyped.md"
printf -- '- [No Type](untyped.md): u\n' >> "$ZW/concepts/index.md"
git -C "$ZW" add -A
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']={}; json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json"
WIKI_CHECK_INDEX=1 python3 "$H/lint.py" --baseline "$ZW" >/dev/null 2>&1
assert "a rule that counts what a change adds is limited to 0, whatever is staged" "0" "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['advisory_budgets']['no_type_changed'])" "$ZW/wiki.config.json")"
git -C "$ZW" rm -q -f --cached concepts/untyped.md; rm -f "$ZW/concepts/untyped.md"
cp "$ZW/wiki.config.json" "$ZW/config.keep"
printf '{"content_dirs": ["handbook/"], "auto_commit": false,}\n' > "$ZW/wiki.config.json"
out=$(python3 "$H/lint.py" --baseline "$ZW" 2>&1); rc=$?
assert "a config that does not parse is refused" "2" "$rc"
assert_contains "and left as it was" '"handbook/"' "$(cat "$ZW/wiki.config.json")"
mv "$ZW/config.keep" "$ZW/wiki.config.json"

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
