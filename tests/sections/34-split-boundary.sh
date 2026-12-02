#!/usr/bin/env bash
# The core/add-on boundary after the split: core names no add-on anywhere in its tree (code,
# skills, templates) outside the marked transition data; add-ons use only wikilib.STABLE_API;
# core registers exactly three hook events and the add-on none.
# Sourced setup (tests/lib.sh) gives ROOT, CORE, H, WT, X, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- core names no add-on (whole tree) ---"
TERMS='(?<![-\w])board\.py|initiative-check|initiative-validate|queue-expire|log-guard|journal-append|worktrack|initiative_schema|open-asks|parse_aims|queue_owner|INIT-FAIL|initiatives/|log_guard|next_set|assignment_status'
# Allowed: the LEGACY table in hooks/ext.py and the MOVED stubs in bin/wiki-fm (transition data,
# removed one release after the cutover). Everything between those markers is skipped.
hits=$(cd "$CORE" && git ls-files -co --exclude-standard . | grep -v '__pycache__\|VENDOR.manifest' \
  | while IFS= read -r f; do
      python3 - "$f" "$TERMS" <<'PY'
import re, sys
f, terms = sys.argv[1], re.compile(sys.argv[2])
try:
    lines = open(f, encoding="utf-8").read().split("\n")
except (UnicodeDecodeError, OSError):
    sys.exit()
skip = False
for i, l in enumerate(lines, 1):
    if re.match(r"^(LEGACY|MOVED) = \{", l):
        skip = True
    if not skip and terms.search(l):
        print(f"{f}:{i}: {l.strip()[:90]}")
    if skip and l.startswith("}"):
        skip = False
PY
    done)
assert "no add-on term in plugins/compendium/ outside the transition tables" "" "$hits"

echo "--- add-ons use only wikilib.STABLE_API ---"
api=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import wikilib; print(" ".join(wikilib.STABLE_API))' "$H")
used=$(cd "$WT" && grep -rIhoE --exclude-dir=__pycache__ '\bcore\.[a-z_]+\(' ext bin | sed 's/^core\.//; s/($//' | sort -u)
bad=""
for n in $used; do case " $api " in *" $n "*) ;; *) bad="$bad $n" ;; esac; done
assert "every core.X the add-on calls is in STABLE_API" "" "$bad"
# Scripts use worktracklib as "wikilib": everything they call must be stable or worktracklib's own.
own=$(python3 - "$X" <<'PY'
import ast, sys, os
t = ast.parse(open(os.path.join(sys.argv[1], "worktracklib.py"), encoding="utf-8").read())
names = set()
for n in t.body:
    if isinstance(n, (ast.FunctionDef, ast.ClassDef)):
        names.add(n.name)
    elif isinstance(n, ast.Assign):
        names.update(x.id for x in n.targets if isinstance(x, ast.Name))
print(" ".join(sorted(names)))
PY
)
used=$(cd "$WT" && grep -rIhoE --exclude-dir=__pycache__ '\bwikilib\.[A-Za-z_]+' ext bin | sed 's/^wikilib\.//' | grep -vx 'py' | sort -u)
bad=""
for n in $used; do case " $api $own " in *" $n "*) ;; *) bad="$bad $n" ;; esac; done
assert "every wikilib.X in the add-on is stable API or worktracklib's own" "" "$bad"
# worktracklib's own bridge is the one sanctioned getattr: it reads STABLE_API and re-exports
# exactly those names.
sneaky=$(cd "$WT" && grep -rIn --exclude-dir=__pycache__ -E 'from wikilib import|getattr\((wikilib|core),' ext bin \
  | grep -vE '^ext/worktrack/worktracklib\.py:[0-9]+:(STABLE_API = tuple\(getattr\(core, "STABLE_API", \(\)\)\)|    globals\(\)\[_name\] = getattr\(core, _name\))$' || true)
assert "the add-on reaches core only by attribute (the scans above see every use)" "" "$sneaky"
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
assert "core registers exactly SessionStart, Stop and SessionEnd" "SessionEnd SessionStart Stop" "$events"
assert "the add-on registers no hooks" "no" "$([ -e "$WT/hooks/hooks.json" ] && echo yes || echo no)"
assert "the add-on depends on the core plugin" "compendium" \
  "$(python3 -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1])).get("dependencies", [])))' "$WT/.claude-plugin/plugin.json")"
assert "the add-on's launcher is byte-identical to core's" "same" \
  "$(cmp -s "$H/wiki-python.sh" "$WT/hooks/wiki-python.sh" && echo same || echo differ)"
mk=$(python3 -c 'import json,sys; print(" ".join(p["source"] for p in json.load(open(sys.argv[1]))["plugins"]))' "$ROOT/.claude-plugin/marketplace.json")
assert "the marketplace lists both plugins" "./plugins/compendium ./plugins/compendium-worktrack" "$mk"

finish
