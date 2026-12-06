#!/usr/bin/env bash
# lint_on_request: counters a wiki treats as reports, not as commit warnings. At a commit
# (WIKI_CHECK_INDEX=1) their finding lines are left out; the summary still counts them, and a
# lint run by hand lists them. A gate rule or a budgeted counter is never hidden.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

ZW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$ZW" --owner Tester >/dev/null
git -C "$ZW" init -q; git -C "$ZW" config user.name t; git -C "$ZW" config user.email t@t
python3 - "$ZW" <<'PY'
import sys, os
w = sys.argv[1]
fm = "---\ntype: concept\ntitle: {n}\ndescription: A test page.\n---\n"
def put(rel, n, body):
    os.makedirs(os.path.join(w, os.path.dirname(rel)), exist_ok=True)
    open(os.path.join(w, rel), "w", encoding="utf-8").write(fm.format(n=n) + body)
put("concepts/alpha.md", "Alpha", "See [beta](beta.md) and [[a page not written]] and [[beta]].\n")
put("concepts/beta.md", "Beta", "See [alpha](alpha.md).\n")
with open(os.path.join(w, "concepts", "index.md"), "a", encoding="utf-8") as fh:
    fh.write("\n- [Alpha](alpha.md): a\n- [Beta](beta.md): b\n")
PY
git -C "$ZW" add -A; git -C "$ZW" commit -qm seed --no-verify
setcfg() { python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['advisory_budgets']=json.loads(sys.argv[2]); c['lint_on_request']=json.loads(sys.argv[3]); json.dump(c, open(p,'w'), indent=2)" "$ZW/wiki.config.json" "$1" "$2"; }
hand() { bash "$H/lint.sh" "$ZW" 2>&1; }
commit() { WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$ZW" 2>&1; }

setcfg '{}' '[]'
echo "--- unset: a commit lists the finding as before ---"
assert_contains "by hand lists WANTED" "  WANTED [[a page not written]]" "$(hand)"
assert_contains "at a commit too" "  WANTED [[a page not written]]" "$(commit)"

setcfg '{}' '["wanted", "wikilinks", "broken-links", "no-such-rule"]'
echo "--- wanted and wikilinks on request ---"
out=$(commit); rc=$?
assert "the commit no longer lists WANTED" "0" "$(grep -c '^  WANTED' <<<"$out")"
assert "nor WIKILINK" "0" "$(grep -c '^  WIKILINK ' <<<"$out")"
assert_contains "the summary still counts it" "wanted:1" "$out"
assert "and the commit passes" "0" "$rc"
assert_contains "by hand it is still listed" "  WANTED [[a page not written]]" "$(hand)"
assert_contains "by hand WIKILINK too" "  WIKILINK " "$(hand)"

echo "--- a budgeted counter is never hidden ---"
setcfg '{"wikilinks": 0}' '["wanted", "wikilinks"]'
out=$(commit); rc=$?
assert_contains "the budgeted WIKILINK line shows at a commit" "  WIKILINK " "$out"
assert "and it refuses" "1" "$rc"

echo "--- a gate rule is never hidden ---"
setcfg '{}' '["broken-links"]'
printf -- '---\ntype: concept\ntitle: Alpha\ndescription: A test page.\n---\nSee [beta](beta.md) and [gone](gone.md).\n' > "$ZW/concepts/alpha.md"
git -C "$ZW" add -A
out=$(commit); rc=$?
assert_contains "BROKEN still shows" "  BROKEN " "$out"
assert "and refuses" "1" "$rc"
rm -rf "$(dirname "$ZW")"

finish
