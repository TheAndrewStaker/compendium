#!/usr/bin/env bash
# The frontmatter field guide (plugins/compendium/docs/frontmatter-fields.md) and the deck's
# Frontmatter tab name every key the code knows: OKF's (bin/wiki-okf OKF_KEYS), the old keys
# lint --fix converts (wikilib.LEGACY_KEYS), the per-type keys (type_requirements), and the
# signal template's keys. A key added to the code without a line in the guide fails here.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

GUIDE="$CORE/docs/frontmatter-fields.md"
DECK="$ROOT/docs/presentation/compendium-workflows.html"
keys=$(python3 - "$CORE" <<'PY'
import ast, json, re, sys
core = sys.argv[1]
src = open(f"{core}/bin/wiki-okf", encoding="utf-8").read()
okf = ast.literal_eval(re.search(r"OKF_KEYS = frozenset\((\{.*?\})\)", src, re.S).group(1))
sys.path.insert(0, f"{core}/hooks"); import wikilib
keys = set(okf) | set(wikilib.LEGACY_KEYS)
for fields in wikilib.DEFAULTS["type_requirements"].values():
    keys |= set(fields)
sig = open(f"{core}/templates/signal.md", encoding="utf-8").read().split("---")[1]
keys |= {k for k in re.findall(r"(?m)^([a-z_]+):", sig)
         if k not in ("first_seen", "touchpoints")}   # template-only, read by nothing
print("\n".join(sorted(keys)))
PY
)
assert "the code yields the key list" "yes" "$([ "$(printf '%s\n' "$keys" | wc -l)" -gt 20 ] && echo yes || echo no)"
missing_g=""; missing_d=""
for k in $keys; do
  grep -qF "\`$k" "$GUIDE" || missing_g="$missing_g $k"
  grep -qF "$k" "$DECK" || missing_d="$missing_d $k"
done
assert "the guide names every key the code knows" "" "$missing_g"
assert "the deck's Frontmatter tab names every key too" "" "$missing_d"
assert_contains "the guide says aliases is the one addition on ordinary pages" "The one addition on ordinary pages" "$(cat "$GUIDE")"
assert_contains "the deck has the two tabs" 'data-tab="fields"' "$(cat "$DECK")"

finish
