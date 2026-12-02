#!/usr/bin/env bash
# OKF interchange export and validation, including v0.2 trust families.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- OKF interchange export and validation ---"
OKF_TMP="$(mktemp -d)"
OKF_WIKI="$OKF_TMP/wiki"
OKF_OUT="$OKF_TMP/export"
cp -R "$CORE/templates/tree" "$OKF_WIKI"
mkdir -p "$OKF_WIKI/sources"
printf 'private raw source\n' > "$OKF_WIKI/sources/private.md"
printf '%s\n' '---' 'type: concept' 'title: Exported concept' '---' 'Body.' > "$OKF_WIKI/concepts/exported.md"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" >/dev/null; rc=$?
assert "OKF export succeeds" "0" "$rc"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "OKF exported bundle validates" "0" "$rc"
assert_contains "OKF root index declares okf_version" 'okf_version: "0.2"' "$(head -3 "$OKF_OUT/index.md")"
assert "OKF per-dir index has no frontmatter" "0" "$(head -1 "$OKF_OUT/concepts/index.md" | grep -c '^---$')"
assert_contains "OKF exporter generates navigation section" "# concepts" "$(cat "$OKF_OUT/concepts/index.md")"
assert "OKF export excludes raw sources" "no" "$([ -e "$OKF_OUT/sources/private.md" ] && echo yes || echo no)"

echo "--- OKF v0.2: trust families synthesized at export, judged at validation ---"
printf '{"okf": {"generated_by": "wiki-export/0.1.0", "verifier": "human:owner"}}\n' > "$OKF_WIKI/wiki.config.json"
cat > "$OKF_WIKI/concepts/trust.md" <<'EOF'
---
type: concept
title: Trust signals
timestamp: 2026-01-02
reviewed: 2026-01-03
synthesized_from: [https://example.com/spec, exported.md, ../sources/private.md]
stale_after: 2026-12-31
---
Status: Superseded by [exported](exported.md).
EOF
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null; rc=$?
assert "OKF v0.2 export succeeds" "0" "$rc"
trust=$(cat "$OKF_OUT/concepts/trust.md")
assert_contains "a date-only timestamp gains an offset" "timestamp: 2026-01-02T12:00:00+00:00" "$trust"
assert_contains "generated carries the configured producer" "by: wiki-export/0.1.0" "$trust"
assert_contains "generated.at mirrors the timestamp" "at: 2026-01-02T12:00:00+00:00" "$trust"
assert_contains "verified comes from reviewed" "- by: human:owner" "$trust"
assert_contains "a URL source keeps its resource" 'resource: "https://example.com/spec"' "$trust"
assert_contains "a bundled page source is bundle-relative" 'resource: "/concepts/exported.md"' "$trust"
assert "a source outside the bundle gets no sources entry" "0" "$(printf '%s' "$trust" | grep -c 'resource: .*private')"
assert "the legacy synthesized_from line is kept" "1" "$(printf '%s' "$trust" | grep -c '^synthesized_from:')"
assert_contains "the supersede marker maps to deprecated" "status: deprecated" "$trust"
assert_contains "stale_after gains an offset" "stale_after: 2026-12-31T12:00:00+00:00" "$trust"
printf '{"okf": {"generated_by": "wiki-export"}}\n' > "$OKF_WIKI/wiki.config.json"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null
plugin_ver=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version", ""))' "$CORE/.claude-plugin/plugin.json")
[ -n "$plugin_ver" ] || plugin_ver=$(git -C "$ROOT" rev-parse --short HEAD)
assert_contains "a bare producer gains the plugin version" "by: wiki-export/$plugin_ver" "$(cat "$OKF_OUT/concepts/trust.md")"
printf '{"okf": {"generated_by": "wiki-export/0.1.0", "verifier": "human:owner"}}\n' > "$OKF_WIKI/wiki.config.json"
assert "a page without a producer config gets no generated block" "0" "$(grep -c '^generated:' "$OKF_OUT/concepts/exported.md")"
printf '%s\n' '---' 'type: concept' 'title: Bad status' 'status: retired' '---' 'x' > "$OKF_OUT/concepts/badstatus.md"
okf_bad=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "a status outside the enum fails validation" "1" "$rc"
assert_contains "and is named" "INVALID_STATUS concepts/badstatus.md" "$okf_bad"
rm "$OKF_OUT/concepts/badstatus.md"
printf '%s\n' '---' 'type: Attested Computation' 'title: No runtime' '---' 'x' > "$OKF_OUT/concepts/attested.md"
okf_bad=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "an attested computation without runtime fails" "1" "$rc"
assert_contains "naming the page" "MISSING_RUNTIME concepts/attested.md" "$okf_bad"
rm "$OKF_OUT/concepts/attested.md"
printf '%s\n' '---' 'type: concept' 'title: Naive' 'timestamp: 2026-01-01' '---' 'x' > "$OKF_OUT/concepts/naive.md"
okf_bad=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "a date-only timestamp in a bundle fails" "1" "$rc"
assert_contains "as INVALID_TIMESTAMP" "INVALID_TIMESTAMP concepts/naive.md timestamp" "$okf_bad"
rm "$OKF_OUT/concepts/naive.md"
printf '%s\n' '---' 'okf_version: "0.1"' '---' '' '# Contents' > "$OKF_OUT/index.md"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "a 0.1 root index still validates" "0" "$rc"
printf '%s\n' '---' 'okf_version: "0.2"' '---' '' '# Contents' > "$OKF_OUT/index.md"
printf '%s\n' '---' 'type: concept' 'title: Proposal' 'status: proposal' 'timestamp: 2026-01-02  # stated' '---' 'x' > "$OKF_WIKI/concepts/prop.md"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null 2>&1; rc=$?
assert "a page with an author status outside the enum still exports" "0" "$rc"
prop=$(cat "$OKF_OUT/concepts/prop.md")
assert_contains "the author status is kept under wiki_status" "wiki_status: proposal" "$prop"
assert "and no OKF status is claimed" "0" "$(printf '%s' "$prop" | grep -c '^status:')"
assert_contains "a trailing comment does not stop normalization" "timestamp: 2026-01-02T12:00:00+00:00" "$prop"
printf '%s\n' '---' 'type: [broken' '---' 'invalid YAML' > "$OKF_OUT/concepts/invalid.md"
okf_invalid=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "OKF validator rejects unparseable YAML" "1" "$rc"
assert_contains "OKF validator names invalid YAML" "INVALID_YAML concepts/invalid.md" "$okf_invalid"
rm "$OKF_OUT/concepts/invalid.md"
printf '%s\n' '---' '- not' '- a mapping' '---' 'list frontmatter' > "$OKF_OUT/concepts/listfm.md"
okf_listfm=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "OKF validator rejects non-mapping frontmatter" "1" "$rc"
assert_contains "OKF validator names non-mapping page" "INVALID_YAML concepts/listfm.md" "$okf_listfm"
rm "$OKF_OUT/concepts/listfm.md"
printf '%s\n' '---' 'type: index' '---' 'invalid reserved file' > "$OKF_OUT/concepts/index.md"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "OKF validator rejects reserved frontmatter" "1" "$rc"
rm -rf "$OKF_TMP"

finish
