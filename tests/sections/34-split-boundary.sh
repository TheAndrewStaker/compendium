#!/usr/bin/env bash
# Core stands alone: it names no add-on anywhere in its tree (code, skills, templates), exports a
# stable API for extensions, and registers exactly four hook events.
# Sourced setup (tests/lib.sh) gives ROOT, CORE, H, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- core names no add-on (whole tree, no exceptions) ---"
TERMS='(?<![-\w])board\.py|initiative-check|initiative-validate|queue-expire|log-guard|journal-append|worktrack|initiative_schema|open-asks|parse_aims|queue_owner|INIT-FAIL|initiatives/|log_guard|next_set|assignment_status'
hits=$(cd "$CORE" && git ls-files -co --exclude-standard . | grep -v '__pycache__\|VENDOR.manifest' \
  | python3 -c '
import re, sys
terms = re.compile(sys.argv[1])
for f in sys.stdin.read().split():
    try:
        lines = open(f, encoding="utf-8").read().split("\n")
    except (UnicodeDecodeError, OSError):
        continue
    for i, l in enumerate(lines, 1):
        if terms.search(l):
            print(f"{f}:{i}: {l.strip()[:90]}")
' "$TERMS")
assert "no add-on term anywhere in plugins/compendium/" "" "$hits"

echo "--- the stable API extensions build on ---"
missing=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import wikilib
print(" ".join(n for n in wikilib.STABLE_API if not hasattr(wikilib, n)))' "$H")
assert "every STABLE_API name exists in core" "" "$missing"

echo "--- templates ---"
dups=$(python3 - "$CORE/templates/tree/wiki.config.json" <<'PY'
import json, sys
def hook(pairs):
    seen = set()
    for k, _ in pairs:
        if k in seen:
            print(f"duplicate key {k}")
        seen.add(k)
    return dict(pairs)
json.load(open(sys.argv[1], encoding="utf-8"), object_pairs_hook=hook)
PY
)
assert "the config template has no duplicate keys" "" "$dups"
unknown=$(python3 - "$CORE/templates/tree/wiki.config.json" "$H" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[2]); import wikilib
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
print(" ".join(k for k in cfg if not k.startswith("_") and k not in wikilib.DEFAULTS))
PY
)
assert "every config template key is one core reads" "" "$unknown"
words=$(python3 -c 'import re,sys; t=open(sys.argv[1],encoding="utf-8").read(); print(len(re.findall(r"\S+", t)))' "$CORE/templates/tree/KNOWLEDGE.md")
assert "the KNOWLEDGE.md template stays under 800 words" "yes" "$([ "$words" -lt 800 ] && echo yes || echo "no ($words)")"

echo "--- hook registration ---"
events=$(python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1]))["hooks"])))' "$H/hooks.json")
assert "core registers exactly SessionStart, SubagentStart, Stop and SessionEnd" "SessionEnd SessionStart Stop SubagentStart" "$events"

finish
