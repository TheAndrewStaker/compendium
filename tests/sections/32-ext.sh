#!/usr/bin/env bash
# extension contract v1 (hooks/ext.py): boundary, discovery, api range, fail-closed checks.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

# ==== extension contract v1 (hooks/ext.py) ====
echo "--- boundary: core lifecycle scripts name no add-on script ---"
for f in pre-commit lint.sh auto-commit.sh session-status.sh; do
  hits=$(grep -nE 'board\.py|initiative-check|queue-expire|log-guard|journal-append|signals-board|worktrack|initiative_schema|open-asks|parse_aims|queue_owner|INIT-FAIL' "$H/$f" || true)
  assert "$f names no add-on" "" "$hits"
done

echo "--- ext.py: discovery, api range, fail-closed check, wiki-resident extension ---"
XW="$(mktemp -d)/wiki"
mkdir -p "$XW"/{notes,hooks,.wiki/ext/demo}
cp -r "$H"/* "$XW/hooks/" 2>/dev/null
chmod +x "$XW"/hooks/*.sh "$XW"/hooks/*.py "$XW/hooks/pre-commit" 2>/dev/null
printf -- '---\ntype: index\ntitle: K\n---\n[n](notes/n.md)\n' > "$XW/KNOWLEDGE.md"
printf -- '---\ntype: notes\ntitle: N\n---\nx [k](../KNOWLEDGE.md)\n' > "$XW/notes/n.md"
git -C "$XW" init -q; git -C "$XW" config user.name t; git -C "$XW" config user.email t@t
printf '{}\n' > "$XW/wiki.config.json"
# worktrack is no longer a built-in: it is listed only once its add-on registers it in the wiki.
assert "an unregistered add-on is not listed" "" "$(python3 "$H/ext.py" list "$XW" | grep '^worktrack')"
wt_enable "$XW"
assert_contains "a registered wiki-resident add-on is listed" "worktrack" "$(python3 "$H/ext.py" list "$XW")"
printf '{}\n' > "$XW/wiki.config.json"
assert "an opt-in built-in is off without its config key" "" "$(python3 "$H/ext.py" list "$XW" | grep '^signals')"
printf '{"signals": {"dir": "signals/"}}\n' > "$XW/wiki.config.json"
assert_contains "and on with it" "signals" "$(python3 "$H/ext.py" list "$XW")"
cat > "$XW/.wiki/ext/demo/check.py" <<'EOF'
import os, sys
n = int(open(os.path.join(os.environ["WIKI_EXT_DIR"], "fails")).read() or 0)
for i in range(n):
    print(f"  DEMO-FAIL notes/n.md demo failure {i}")
print(f"EXT demo fail={n} warn=0 demo-fail={n}")
EOF
printf '0' > "$XW/.wiki/ext/demo/fails"
mkdemo() { printf '{"api": %s, "name": "demo", "gate_codes": ["DEMO-FAIL"], "fail_message": "demo gate", "phases": {"check": [{"run": "%s"}], "session-context": [{"run": "ctx.py", "label": "DEMO:"}]}}\n' "$1" "${2:-check.py}" > "$XW/.wiki/ext/demo/ext.json"; }
printf 'print("demo context")\n' > "$XW/.wiki/ext/demo/ctx.py"
mkdemo 1
printf '{"extensions": ["demo"]}\n' > "$XW/wiki.config.json"
assert_contains "a listed wiki-resident extension is discovered" "demo	1	" "$(python3 "$H/ext.py" list "$XW")"
assert_contains "its gate codes join the gate" "DEMO-FAIL" "$(python3 "$H/ext.py" gate-codes "$XW")"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a clean extension check passes the lint" "0" "$rc"
assert_contains "and its counter joins the summary" "demo-fail:0" "$out"
printf '2' > "$XW/.wiki/ext/demo/fails"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "extension gate failures fail the lint" "1" "$rc"
assert_contains "with the extension's lines" "DEMO-FAIL notes/n.md demo failure 1" "$out"
assert_contains "and its fail message" "FAIL (demo gate)" "$out"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$XW" 2>&1)
assert_contains "gate-only output names the extension's gate lines" "DEMO-FAIL notes/n.md" "$out"
printf '0' > "$XW/.wiki/ext/demo/fails"
printf 'import sys; sys.exit(3)\n' > "$XW/.wiki/ext/demo/crash.py"
mkdemo 1 crash.py
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a check that ends without its summary line fails closed" "2" "$rc"
assert_contains "and says so" "EXT-CRASH demo" "$out"
mkdemo 1 nowhere.py
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a missing check script fails closed" "2" "$rc"
assert_contains "naming it" "EXT-MISSING demo" "$out"
mkdemo 2
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "an api newer than core fails closed" "2" "$rc"
assert_contains "with EXT-API and the fix" "remove \"demo\" from \"extensions\"" "$out"
mkdemo '"one"'
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a non-integer api fails closed" "2" "$rc"
mkdemo 1
out=$(WIKI_EXT_TEST_API=2:1,2 bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "an older api a later core still supports runs" "0" "$rc"
assert_contains "with a deprecation warning" "EXT-API-DEPRECATED demo" "$out"
out=$(WIKI_EXT_TEST_API=3:2,3 bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "an api the core dropped fails closed" "2" "$rc"
rm -rf "$XW/.wiki/ext/demo"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "a listed extension whose files are gone fails closed" "2" "$rc"
assert_contains "with EXT-MISSING" "EXT-MISSING demo" "$out"
printf '{}\n' > "$XW/wiki.config.json"
out=$(bash "$H/lint.sh" "$XW" 2>&1); rc=$?
assert "unlisting the extension is the way out" "0" "$rc"
mkdir -p "$XW/.wiki/ext/demo"; printf 'print("demo context")\n' > "$XW/.wiki/ext/demo/ctx.py"
printf '{"api": 1, "name": "demo", "phases": {"session-context": [{"run": "ctx.py", "label": "DEMO:"}]}}\n' > "$XW/.wiki/ext/demo/ext.json"
printf '{"extensions": ["demo"]}\n' > "$XW/wiki.config.json"
out=$(printf '{}' | python3 "$H/ext.py" run session-context "$XW")
assert_contains "session-context plain text becomes labelled context" '"context": "DEMO:\ndemo context"' "$out"
out=$(printf '{}' | python3 "$H/ext.py" run stop "$XW")
assert "a phase an extension does not register prints nothing" "" "$out"
rm -rf "$(dirname "$XW")"

finish
