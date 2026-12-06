#!/usr/bin/env bash
# The agent contract routes each task to its skill: an agent that reads only the contract and
# KNOWLEDGE.md otherwise does the task by hand and skips the steps only the skill carries.
# Every shipped skill is either named in the contract's routing rule or listed here as one the
# user starts on purpose.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

TPL="$CORE/templates/tree/AGENTS.md"
RULE="$(awk '/^- \*\*Use the skill for its task\.\*\*/{f=1} f&&/^- \*\*/&&!/Use the skill/{exit} f' "$TPL")"
assert "the contract has the routing rule" "1" "$([ -n "$RULE" ] && echo 1 || echo 0)"

USER_STARTED=" wiki-setup wiki-init migrate "
for d in "$CORE"/skills/*/; do
  s="$(basename "$d")"
  case "$USER_STARTED" in *" $s "*) continue ;; esac
  assert_contains "the routing rule names $s" "\`$s\`" "$RULE"
done

echo "--- a wiki whose contract predates the rule is told so ---"
TW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$TW" --owner Tester >/dev/null
assert "a fresh wiki has the rule" "0" "$(python3 - "$TW" "$H" <<'PY'
import sys
sys.path.insert(0, sys.argv[2])
import wikilib
print(sum("Use the skill" in g for g in wikilib.contract_gaps(sys.argv[1], sys.argv[2])))
PY
)"
python3 - "$TW/AGENTS.md" <<'PY'
import re, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
t = re.sub(r"(?ms)^- \*\*Use the skill for its task\.\*\*.*?(?=^- \*\*)", "", t)
open(p, "w", encoding="utf-8", newline="\n").write(t)
PY
assert "a contract without it reports the gap" "1" "$(python3 - "$TW" "$H" <<'PY'
import sys
sys.path.insert(0, sys.argv[2])
import wikilib
print(sum("Use the skill" in g for g in wikilib.contract_gaps(sys.argv[1], sys.argv[2])))
PY
)"
rm -rf "$(dirname "$TW")"

finish
