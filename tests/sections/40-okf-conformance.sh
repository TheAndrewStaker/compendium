#!/usr/bin/env bash
# Conformance against Google's own OKF v0.3 validator (pinned in tests/vendor/okf/, see its
# README): a wiki-okf export passes it with zero errors, and wiki-okf validate agrees with it
# on bundles that break the spec. Skipped without PyYAML, which the reference validator needs.
# Sourced setup (tests/lib.sh) gives ROOT, CORE, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

REF="$ROOT/tests/vendor/okf/validate.py"
if ! python3 -E -c "import yaml" 2>/dev/null; then
  echo "SKIP  no PyYAML: the reference validator cannot run"
  finish; exit 0
fi

echo "--- an export of a wiki on every field we write passes the reference validator ---"
W="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$W" --owner Sam >/dev/null 2>&1
mkdir -p "$W/concepts" "$W/decisions" "$W/sources"
printf 'raw\n' > "$W/sources/s.md"
cat > "$W/concepts/alpha.md" <<'EOF'
---
type: concept
title: Alpha
description: The first concept.
tags: [a, b]
aliases: [first]
generated: {by: "process:compendium", at: "2026-02-01"}
verified: {by: "process:compendium", at: "2026-02-03T10:00:00Z"}
sources:
  - resource: "../sources/s.md"
  - resource: "https://example.com/alpha"
    id: alpha-src
    title: "Alpha, the source"
    author: "human:sam"
  - resource: "beta.md"
stale_after: 2027-01-01
---
Alpha links to [beta](beta.md), per its source[^alpha-src].

[^alpha-src]: The alpha write-up.
EOF
cat > "$W/concepts/beta.md" <<'EOF'
---
type: concept
title: Beta
timestamp: 2025-12-01
reviewed: 2025-12-05
synthesized_from: [alpha.md, https://example.com/beta]
---
Beta links to [alpha](alpha.md).
EOF
cat > "$W/decisions/old.md" <<'EOF'
---
type: decision-log
title: Old decision
status: decided
superseded_by: ../concepts/alpha.md
assignment_status: active
---
Status: Superseded by [alpha](../concepts/alpha.md).
EOF
printf '{"okf": {"title": "Test bundle", "description": "A bundle for conformance.", "license": "CC-BY-4.0"}}\n' \
  > "$W/wiki.config.json"
O="$(mktemp -d)/okf"
python3 "$CORE/bin/wiki-okf" export "$W" "$O" >/dev/null 2>&1; rc=$?
assert "the export succeeds" "0" "$rc"
ref=$(python3 -E "$REF" "$O" 2>&1); rc=$?
assert "the reference validator accepts it" "0" "$rc"
assert_contains "with zero errors" " 0 errors" "$ref"
assert "and no warnings" "0" "$(printf '%s\n' "$ref" | grep -c ' warning ')"
ext=$(printf '%s\n' "$ref" | grep 'I203' || true)
assert_contains "the only unprefixed extension key is aliases, on purpose" "aliases" "$ext"
assert "nothing else unprefixed" "0" "$(printf '%s\n' "$ext" | grep -v 'prefix: aliases ' | grep -c I203)"
alpha=$(cat "$O/concepts/alpha.md")
assert_contains "a source keeps the id its footnote cites (OKF 5.1)" "id: alpha-src" "$alpha"
assert_contains "and its title" 'title: "Alpha, the source"' "$alpha"
assert_contains "and its author (an OKF actor)" 'author: "human:sam"' "$alpha"

echo "--- wiki-okf validate agrees with the reference on broken bundles ---"
agree() { # agree <label> <file content>
  B="$(mktemp -d)/b"; mkdir -p "$B/concepts"
  printf -- '---\nokf_version: "0.3"\n---\n\n# Contents\n\n* [concepts](concepts/) - group\n' > "$B/index.md"
  printf -- '# concepts\n\n* [X](x.md) - x\n' > "$B/concepts/index.md"
  printf -- '%s\n' "$2" > "$B/concepts/x.md"
  python3 -E "$REF" "$B" >/dev/null 2>&1; r1=$?
  python3 "$CORE/bin/wiki-okf" validate "$B" >/dev/null 2>&1; r2=$?
  assert "both validators agree: $1" "$r1" "$r2"
  rm -rf "$(dirname "$B")"
}
agree "a good page passes" $'---\ntype: concept\ntitle: X\n---\nx'
agree "a status outside the enum fails" $'---\ntype: concept\nstatus: retired\n---\nx'
agree "a date-time without an offset fails" $'---\ntype: concept\nstale_after: 2026-01-01T10:00:00\n---\nx'
agree "unparseable frontmatter fails" $'---\ntype: [broken\n---\nx'
agree "a generated without by fails" $'---\ntype: concept\ngenerated: {at: "2026-01-01"}\n---\nx'
agree "a sources entry without resource fails" $'---\ntype: concept\nsources:\n  - id: a\n---\nx'
agree "a page without type is skipped, not an error" $'---\ntitle: X\n---\nx'
agree "a repeated key fails (E007)" $'---\ntype: concept\ntitle: X\ntitle: Y\n---\nx'
logagree() { # logagree <label> <log.md content>
  B="$(mktemp -d)/b"; mkdir -p "$B/concepts"
  printf -- '---\nokf_version: "0.3"\n---\n\n# Contents\n\n* [concepts](concepts/) - group\n' > "$B/index.md"
  printf -- '# concepts\n\n* [X](x.md) - x\n' > "$B/concepts/index.md"
  printf -- '---\ntype: concept\ntitle: X\n---\nx\n' > "$B/concepts/x.md"
  printf -- '%s\n' "$2" > "$B/log.md"
  python3 -E "$REF" "$B" >/dev/null 2>&1; r1=$?
  python3 "$CORE/bin/wiki-okf" validate "$B" >/dev/null 2>&1; r2=$?
  assert "both validators agree: $1" "$r1" "$r2"
  rm -rf "$(dirname "$B")"
}
logagree "a log.md with no date headings is conformant" $'# Log\n\nNothing yet.'
logagree "a log.md heading that is not a date fails (E005)" $'# Log\n\n## yesterday\n- x'
logagree "a dated log.md passes" $'# Log\n\n## 2026-12-04\n- x'
rm -rf "$(dirname "$W")" "$(dirname "$O")"

finish
