#!/usr/bin/env bash
# OKF interchange export and validation, including the v0.3 trust fields.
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
assert_contains "OKF root index declares okf_version" 'okf_version: "0.3"' "$(head -3 "$OKF_OUT/index.md")"
assert "OKF per-dir index has no frontmatter" "0" "$(head -1 "$OKF_OUT/concepts/index.md" | grep -c '^---$')"
assert_contains "OKF exporter generates navigation section" "# concepts" "$(cat "$OKF_OUT/concepts/index.md")"
assert "OKF export excludes raw sources" "no" "$([ -e "$OKF_OUT/sources/private.md" ] && echo yes || echo no)"

echo "--- OKF v0.3: legacy keys mapped at export, judged at validation ---"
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
assert "OKF v0.3 export succeeds" "0" "$rc"
trust=$(cat "$OKF_OUT/concepts/trust.md")
assert "the legacy timestamp is replaced by generated" "0" "$(printf '%s' "$trust" | grep -c '^timestamp:')"
assert_contains "generated comes from the legacy timestamp, by the configured producer" \
  'generated: {by: "wiki-export/0.1.0", at: "2026-01-02T00:00:00Z"}' "$trust"
assert_contains "verified comes from reviewed, by the configured verifier" \
  'verified: {by: "human:owner", at: "2026-01-03T00:00:00Z"}' "$trust"
assert "the legacy reviewed key is not exported" "0" "$(printf '%s' "$trust" | grep -c '^reviewed:')"
assert_contains "a URL source keeps its resource" 'resource: "https://example.com/spec"' "$trust"
assert_contains "a bundled page source is bundle-relative" 'resource: "/concepts/exported.md"' "$trust"
assert "a source outside the bundle gets no sources entry" "0" "$(printf '%s' "$trust" | grep -c 'resource: .*private')"
assert "the legacy synthesized_from is never exported (it may name this machine)" "0" \
  "$(printf '%s' "$trust" | grep -c '^synthesized_from:')"
assert_contains "the supersede marker maps to deprecated" "status: deprecated" "$trust"
assert_contains "a date-only stale_after stays valid" "stale_after: 2026-12-31" "$trust"
printf '{"okf": {"generated_by": "wiki-export"}}\n' > "$OKF_WIKI/wiki.config.json"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null
plugin_ver=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version", ""))' "$CORE/.claude-plugin/plugin.json")
[ -n "$plugin_ver" ] || plugin_ver=$(git -C "$ROOT" rev-parse --short HEAD)
assert_contains "a bare producer gains the plugin version" "by: \"wiki-export/$plugin_ver\"" "$(cat "$OKF_OUT/concepts/trust.md")"
assert_contains "with no verifier configured, a legacy reviewed is machine-confirmed" \
  'verified: {by: "process:compendium", at: "2026-01-03T00:00:00Z"}' "$(cat "$OKF_OUT/concepts/trust.md")"
assert "a page with no date gets no generated block" "0" "$(grep -c '^generated:' "$OKF_OUT/concepts/exported.md")"

echo "--- OKF v0.3: native fields pass through; local paths never leave the machine ---"
printf '{}\n' > "$OKF_WIKI/wiki.config.json"
cat > "$OKF_WIKI/concepts/native.md" <<'EOF'
---
type: concept
title: Native
generated: {by: "process:compendium", at: "2026-02-01T10:00:00Z"}
verified: {by: "process:compendium", at: "2026-02-02T10:00:00Z"}
sources:
  - resource: "https://example.com/a"
  - resource: "exported.md"
  - resource: "C:/Users/someone/secret/notes.txt"
  - resource: "team repo, docs/_private handoff"
superseded_by: exported.md
assignment_status: active
aliases: [nat]
---
Body.
EOF
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null; rc=$?
assert "a native-field page exports" "0" "$rc"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "and the bundle validates" "0" "$rc"
native=$(cat "$OKF_OUT/concepts/native.md")
assert_contains "native generated passes through" 'generated: {by: "process:compendium", at: "2026-02-01T10:00:00Z"}' "$native"
assert_contains "native verified passes through" 'verified: {by: "process:compendium", at: "2026-02-02T10:00:00Z"}' "$native"
assert_contains "a native URL source is kept" 'resource: "https://example.com/a"' "$native"
assert_contains "a native page source is bundle-relative" 'resource: "/concepts/exported.md"' "$native"
assert "a local absolute path never leaves the machine" "0" "$(printf '%s' "$native" | grep -c 'secret')"
assert_contains "superseded_by becomes a bundle-root path" 'superseded_by: "/concepts/exported.md"' "$native"
assert_contains "our own keys leave prefixed (v0.3 §4.1)" "x-compendium-assignment-status: active" "$native"
assert_contains "aliases stays as written" "aliases: [nat]" "$native"
assert_contains "the root index carries a title" 'title: "' "$(head -4 "$OKF_OUT/index.md")"
assert "a free-text source is not exported by default" "0" "$(printf '%s' "$native" | grep -c '_private')"
printf '{"okf": {"export_descriptors": true}}\n' > "$OKF_WIKI/wiki.config.json"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null
assert_contains "with export_descriptors, free text is a scope descriptor" \
  'resource: "team repo, docs/_private handoff"' "$(cat "$OKF_OUT/concepts/native.md")"
assert "but a local path still is not" "0" "$(grep -c 'secret' "$OKF_OUT/concepts/native.md")"
rm "$OKF_WIKI/concepts/native.md"
printf '{"okf": {"generated_by": "wiki-export/0.1.0", "verifier": "human:owner"}}\n' > "$OKF_WIKI/wiki.config.json"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null
printf '%s\n' '---' 'type: concept' 'title: Bad status' 'status: retired' '---' 'x' > "$OKF_OUT/concepts/badstatus.md"
okf_bad=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "a status outside the enum is a warning, as in the reference (W105): still conformant" "0" "$rc"
assert_contains "and is named" "WARN INVALID_STATUS concepts/badstatus.md" "$okf_bad"
python3 "$CORE/bin/wiki-okf" validate --strict "$OKF_OUT" >/dev/null 2>&1; rc=$?
assert "--strict fails on it" "1" "$rc"
rm "$OKF_OUT/concepts/badstatus.md"
printf '%s\n' '---' 'type: Attested Computation' 'title: No runtime' '---' 'x' > "$OKF_OUT/concepts/attested.md"
okf_bad=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "an attested computation without runtime is a warning (W111)" "0" "$rc"
assert_contains "naming the page" "WARN MISSING_RUNTIME concepts/attested.md" "$okf_bad"
rm "$OKF_OUT/concepts/attested.md"
printf '%s\n' '---' 'type: concept' 'title: Naive' 'stale_after: 2026-01-01T10:00:00' '---' 'x' > "$OKF_OUT/concepts/naive.md"
okf_bad=$(python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" 2>&1); rc=$?
assert "a date-time without an offset is a warning (W101)" "0" "$rc"
assert_contains "as INVALID_TIMESTAMP" "WARN INVALID_TIMESTAMP concepts/naive.md stale_after" "$okf_bad"
rm "$OKF_OUT/concepts/naive.md"
printf '%s\n' '---' 'title: Untyped' '---' 'x' > "$OKF_OUT/concepts/untyped.md"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "a page without type is not a concept, not an error (v0.3 §3.2)" "0" "$rc"
rm "$OKF_OUT/concepts/untyped.md"
printf '%s\n' '---' 'type: concept' 'title: Src' 'sources:' '  - resource: "https://x.y"' '---' 'x' > "$OKF_OUT/concepts/src.md"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "a source entry without id is valid (v0.3 §5.1)" "0" "$rc"
rm "$OKF_OUT/concepts/src.md"
printf '%s\n' '---' 'okf_version: "0.1"' '---' '' '# Contents' > "$OKF_OUT/index.md"
python3 "$CORE/bin/wiki-okf" validate "$OKF_OUT" >/dev/null; rc=$?
assert "a 0.1 root index still validates" "0" "$rc"
printf '%s\n' '---' 'okf_version: "0.2"' '---' '' '# Contents' > "$OKF_OUT/index.md"
printf '%s\n' '---' 'type: concept' 'title: Proposal' 'status: proposal' 'timestamp: 2026-01-02  # stated' '---' 'x' > "$OKF_WIKI/concepts/prop.md"
python3 "$CORE/bin/wiki-okf" export "$OKF_WIKI" "$OKF_OUT" --force >/dev/null 2>&1; rc=$?
assert "a page with an author status outside the enum still exports" "0" "$rc"
prop=$(cat "$OKF_OUT/concepts/prop.md")
assert_contains "the author status is kept as an x-compendium extension" "x-compendium-status: proposal" "$prop"
assert "and no OKF status is claimed" "0" "$(printf '%s' "$prop" | grep -c '^status:')"
assert_contains "a trailing comment does not stop the generated mapping" 'at: "2026-01-02T00:00:00Z"}' "$prop"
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
