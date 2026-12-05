#!/usr/bin/env bash
# External-pointer pages keep their target in OKF's own `resource` (SPEC 4.1: "A URI that
# uniquely identifies the underlying asset that the concept describes"), not compendium's old
# `remote_url`. Old pages keep passing (legacy read), `lint --fix` converts them, and the export
# writes `resource`. Also: `wiki lint` runs lint.sh through Git Bash (a bare "bash" from Python
# on Windows is WSL's, which cannot see C:/ paths).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

PW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$PW" --owner Tester >/dev/null
python3 "$CORE/bin/wiki-vendor" --install "$PW" >/dev/null
git -C "$PW" init -q; git -C "$PW" config user.name t; git -C "$PW" config user.email t@t
git -C "$PW" config core.hooksPath hooks

echo "--- a new pointer is written with resource ---"
python3 "$CORE/bin/wiki" --root "$PW" pointer --title "Team handbook" \
  --url https://example.invalid/handbook --remote-path docs/handbook.md --audience team \
  --destination reference/team-handbook.md >/dev/null; rc=$?
assert "pointer creation succeeds" "0" "$rc"
page="$(cat "$PW/reference/team-handbook.md")"
assert_contains "the target is OKF's resource" 'resource: "https://example.invalid/handbook"' "$page"
assert "and not the old remote_url" "0" "$(printf '%s\n' "$page" | grep -c '^remote_url:')"
assert "a new pointer has no MISSING-FIELD" "0" "$(python3 "$H/lint-core.py" "$PW" 2>&1 | grep -c 'MISSING-FIELD reference/team-handbook.md')"

echo "--- an old pointer still passes, and lint --fix converts it ---"
old="$PW/reference/old-pointer.md"
cat > "$old" <<'EOF'
---
type: external-pointer
title: Old pointer
description: A pointer written before resource.
remote_url: "https://example.invalid/old"
remote_path: docs/old.md
audience: team
---
Canonical team home: [Old pointer](https://example.invalid/old) at `docs/old.md`.
EOF
assert "the old key is read as resource (no MISSING-FIELD)" "0" "$(python3 "$H/lint-core.py" "$PW" 2>&1 | grep -c 'MISSING-FIELD reference/old-pointer.md')"
git -C "$PW" add -A   # lint --fix works on tracked pages
python3 "$CORE/bin/wiki" --root "$PW" lint --fix >/dev/null 2>&1
assert_contains "--fix renames remote_url to resource, value kept" 'resource: "https://example.invalid/old"' "$(cat "$old")"
assert "and the old key is gone" "0" "$(grep -c '^remote_url:' "$old")"

echo "--- the export writes resource for an unconverted page ---"
cat > "$PW/reference/older.md" <<'EOF'
---
type: external-pointer
title: Older pointer
remote_url: https://example.invalid/older
remote_path: docs/older.md
audience: team
---
Body.
EOF
OUT="$(dirname "$PW")/bundle"
python3 "$CORE/bin/wiki-okf" export "$PW" "$OUT" >/dev/null 2>&1
exp="$(cat "$OUT/reference/older.md" 2>/dev/null)"
assert_contains "exported page has resource" 'resource: "https://example.invalid/older"' "$exp"
assert "and no remote_url in any form" "0" "$(printf '%s\n' "$exp" | grep -c 'remote-url\|remote_url')"
assert_contains "remote_path stays ours, prefixed" "x-compendium-remote-path" "$exp"

echo "--- wiki lint runs lint.sh (Git Bash on Windows) ---"
python3 "$CORE/bin/wiki" --root "$PW" lint >/dev/null 2>&1; rc=$?
assert "wiki lint reaches lint.sh (exit is not 126/127)" "no" "$([ "$rc" -ge 126 ] && echo yes || echo no)"
assert "and does not print a missing lint.sh" "0" "$(python3 "$CORE/bin/wiki" --root "$PW" lint 2>&1 | grep -c 'lint.sh: No such file')"

echo "--- the pointer dead-end exemption needs a target ---"
cat > "$PW/reference/no-target.md" <<'EOF'
---
type: external-pointer
title: No target
---
Plain notes with no link and no target.
EOF
printf -- '- [No target](no-target.md)\n' >> "$PW/reference/index.md"
git -C "$PW" add -A
assert "a targetless pointer is a dead end" "1" "$(python3 "$H/lint-core.py" "$PW" 2>&1 | grep -c 'DEADEND reference/no-target.md')"
python3 - "$PW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); c["advisory_budgets"]["deadend"] = 0
json.dump(c, open(p, "w"), indent=2)
PY
out=$(bash "$PW/hooks/lint.sh" "$PW" 2>&1); rc=$?
assert "and the deadend budget refuses it at the gate" "1" "$rc"
assert_contains "naming it" "DEADEND reference/no-target.md" "$out"
for k in resource remote_url; do
  printf -- '---\ntype: external-pointer\ntitle: No target\n%s: "https://example.invalid/t"\n---\nPlain notes.\n' "$k" > "$PW/reference/no-target.md"
  assert "a pointer with $k is exempt" "0" "$(python3 "$H/lint-core.py" "$PW" 2>&1 | grep -c 'DEADEND reference/no-target.md')"
done
rm -rf "$(dirname "$PW")"

finish
