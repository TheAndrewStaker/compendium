#!/usr/bin/env bash
# model-neutral CLI, spoke pointers, error-rule refusal and labelled retrieval eval on the c3 fixture wiki.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

w_at_c3
# the c3 rename moved beta.md: refresh the fixture's lint_skip so its backlog is still listed
python3 "$H/lint.py" --baseline "$W" >/dev/null
git -C "$W" add -A >/dev/null 2>&1
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c3-baseline

echo "--- model-neutral CLI, spoke pointers, and error-rule refusal ---"
cli_query=$(python3 "$CORE/bin/wiki" --root "$W" query beta concept | head -1)
assert_contains "unified CLI delegates deterministic query" "concepts/beta-renamed.md" "$cli_query"
CLI_TMP="$(mktemp -d)"
mkdir -p "$CLI_TMP/reference"
printf '{"topology":"hub-and-spokes","auto_commit":false,"auto_push":false}\n' > "$CLI_TMP/wiki.config.json"
python3 "$CORE/bin/wiki" --root "$CLI_TMP" pointer --title "Team handbook" \
  --url https://example.invalid/handbook --remote-path docs/handbook.md --audience team \
  --destination reference/team-handbook.md >/dev/null; rc=$?
assert "pointer creation succeeds" "0" "$rc"
assert_contains "pointer records the target in OKF resource" "resource: \"https://example.invalid/handbook\"" "$(cat "$CLI_TMP/reference/team-handbook.md")"
assert_contains "pointer records audience" "audience: \"team\"" "$(cat "$CLI_TMP/reference/team-handbook.md")"
# A wiki that declares its types still takes a pointer: no dead end, no unknown type.
printf '{"types":["concept"]}\n' > "$CLI_TMP/wiki.config.json"
git -C "$CLI_TMP" init -q; git -C "$CLI_TMP" add -A
pl=$(cd "$CLI_TMP" && python3 "$H/lint-core.py" . 2>&1; python3 "$H/vocab-check.py" . 2>&1)
assert "a pointer page is no dead end" "" "$(printf '%s\n' "$pl" | grep 'DEADEND reference/team-handbook.md' || true)"
assert "and its type needs no entry in types" "" "$(printf '%s\n' "$pl" | grep 'UNKNOWN-TYPE reference/team-handbook.md' || true)"
printf '{"topology":"hub-and-spokes","auto_commit":false,"auto_push":false}\n' > "$CLI_TMP/wiki.config.json"
cli_status=$(python3 "$CORE/bin/wiki" --root "$CLI_TMP" status)
assert_contains "unified status reports topology" "topology: hub-and-spokes" "$cli_status"
rm -rf "$CLI_TMP"
# The fixture's orphan is listed in lint_skip, so lint passes; with no skip list every error rule refuses.
budget_out=$(bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "the fixture backlog is skipped through lint_skip (lint passes)" "0" "$rc"
printf '{}\n' > "$W/wiki.config.json"
budget_out=$(bash "$H/lint.sh" "$W" 2>&1); rc=$?
assert "an error rule refuses lint with no config (no opt-in needed)" "1" "$rc"
assert_contains "refusal names the failing rule and count" "ERROR orphans=" "$budget_out"
assert_contains "and the verdict lists it" "FAIL (errors:" "$budget_out"
git -C "$W" show HEAD:wiki.config.json > "$W/wiki.config.json"

echo "--- labeled retrieval evaluation ---"
EVAL_CASES="$(mktemp)"
printf '%s\n' '[{"id":"hit","query":"beta concept","expected":["concepts/beta-renamed.md"]},{"id":"miss","query":"term absent everywhere","expected":["concepts/missing.md"]}]' > "$EVAL_CASES"
eval_out=$(python3 "$CORE/bin/wiki" --root "$W" eval --cases "$EVAL_CASES" --k 5 --min-recall 0.5); rc=$?
assert "retrieval eval accepts met recall threshold" "0" "$rc"
assert_contains "retrieval eval reports recall" "recall@5=0.500" "$eval_out"
python3 "$CORE/bin/wiki" --root "$W" eval --cases "$EVAL_CASES" --k 5 --min-recall 0.75 >/dev/null; rc=$?
assert "retrieval eval gates a missed threshold" "1" "$rc"
rm "$EVAL_CASES"

finish
