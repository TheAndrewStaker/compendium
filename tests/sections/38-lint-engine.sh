#!/usr/bin/env bash
# The one-interpreter lint (hooks/lint.py behind hooks/lint.sh) and the P5 lint features:
# extension counters (never limited; an extension refuses by its own fail= count), INDEX-BLURB, the Neighbors-Left: trailer,
# `wiki fm stamp` and `wiki lint --fix`.
# Sourced setup (tests/lib.sh) gives CORE, H, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

LW="$(mktemp -d)/wiki"
python3 "$CORE/bin/wiki-scaffold" "$LW" >/dev/null 2>&1
git -C "$LW" init -q; git -C "$LW" config user.name t; git -C "$LW" config user.email t@t
git -C "$LW" config core.hooksPath hooks
mk() { # mk <rel> <title> <description> <body>
  printf -- '---\ntype: concept\ntitle: %s\ndescription: %s\ntimestamp: 2026-01-01\nstale_after: "2999-01-01"\n---\n%s\n' "$2" "$3" "$4" > "$LW/$1"; }
mk concepts/alpha.md Alpha "The first letter." "Alpha is 42.5% of [beta](beta.md)."
mk concepts/beta.md Beta "The second letter." "Beta links [alpha](alpha.md)."
printf -- '- [Alpha](alpha.md) — The first letter.\n- [Beta](beta.md) — The second letter.\n' >> "$LW/concepts/index.md"
git -C "$LW" add -A; git -C "$LW" commit -qm init >/dev/null 2>&1
assert "the fixture commits through the gate" "" "$(git -C "$LW" status --porcelain)"

echo "--- one interpreter, same contract ---"
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a clean wiki lints OK" "0" "$rc"
assert_contains "the summary line is there" "== summary ==  broken-links:0" "$out"
assert_contains "with every commit counter (uncheckable-added last of core's)" "uncheckable-added:" "$out"
assert "and no scheduled counter" "0" "$(printf '%s\n' "$out" | grep -c 'stale:\|neighbors:\|index-blurb:')"
printf -- '---\ntype: concept\ntitle: G\n---\n[x](nowhere.md)\n' > "$LW/concepts/gone.md"
printf -- '- [G](gone.md)\n' >> "$LW/concepts/index.md"
git -C "$LW" add concepts/gone.md          # lint judges tracked pages (staged counts)
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a broken link fails" "1" "$rc"
assert_contains "and is named" "BROKEN" "$out"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$LW/hooks/lint.sh" "$LW" 2>&1)
assert "gate-only prints no header or summary" "no" "$(printf '%s' "$out" | grep -q '== summary' && echo yes || echo no)"
assert_contains "but names the gate line" "BROKEN" "$out"
git -C "$LW" rm -qf concepts/gone.md; git -C "$LW" checkout -q -- concepts/index.md
mv "$LW/hooks/wanted-pages.py" "$LW/hooks/wanted-pages.py.off"
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a missing checker fails closed" "2" "$rc"
assert_contains "naming it" "wanted-pages.py" "$out"
mv "$LW/hooks/wanted-pages.py.off" "$LW/hooks/wanted-pages.py"

echo "--- fail closed ---"
cp "$LW/hooks/lint-core.py" "$LW/lint-core.bak"
printf 'raise RuntimeError("boom")\n' > "$LW/hooks/lint-core.py"
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a crashing lint-core fails closed" "2" "$rc"
assert_contains "showing the crash" "boom" "$out"
mv "$LW/lint-core.bak" "$LW/hooks/lint-core.py"
cp "$LW/hooks/wanted-pages.py" "$LW/wanted.bak"; cp "$LW/wiki.config.json" "$LW/cfg.bak"
printf 'raise RuntimeError("boom")\n' > "$LW/hooks/wanted-pages.py"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a crashing checker fails closed (every error rule refuses, so its counter is always needed)" "2" "$rc"
assert_contains "naming the counter" "counters could not be read: wikilinks" "$out"
mv "$LW/wanted.bak" "$LW/hooks/wanted-pages.py"; mv "$LW/cfg.bak" "$LW/wiki.config.json"
printf '/notes/hidden.md\n' >> "$LW/.gitignore"
printf -- '---\ntype: notes\ntitle: H\n---\nh\n' > "$LW/notes/hidden.md"
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a gitignored page in a default content folder fails (no content_dirs in config)" "1" "$rc"
assert_contains "naming it" "IGNORED-PAGE notes/hidden.md" "$out"
rm "$LW/notes/hidden.md"; git -C "$LW" checkout -q -- .gitignore

echo "--- extension counters cannot be limited: an extension refuses by its own fail= count ---"
mkdir -p "$LW/.wiki/ext/cnt"
printf '{"api": 1, "name": "cnt", "phases": {"check": [{"run": "c.py"}]}}\n' > "$LW/.wiki/ext/cnt/ext.json"
printf 'print("  CNT-NOTE something")\nprint("EXT cnt fail=0 warn=1 notes=3")\n' > "$LW/.wiki/ext/cnt/c.py"
python3 - "$LW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c["extensions"] = ["cnt"]
json.dump(c, open(p, "w"), indent=2)
PY
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "an extension counter alone never refuses" "0" "$rc"
assert_contains "it shows in the summary" "notes:3" "$out"
python3 - "$LW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c["advisory_budgets"] = {"cnt.notes": 2}
json.dump(c, open(p, "w"), indent=2)
PY
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "a <ext>.<counter> limit is no longer read: refused" "1" "$rc"
assert_contains "with the CONFIG line" "  CONFIG advisory_budgets is no longer read" "$out"
assert "and no BUDGET line exists" "0" "$(printf '%s\n' "$out" | grep -c 'BUDGET')"
printf 'print("  CNT-BAD something")\nprint("EXT cnt fail=1 warn=0 notes=3")\n' > "$LW/.wiki/ext/cnt/c.py"
python3 - "$LW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c.pop("advisory_budgets", None)
json.dump(c, open(p, "w"), indent=2)
PY
out=$(bash "$LW/hooks/lint.sh" "$LW" 2>&1); rc=$?
assert "an extension's own fail= count refuses" "1" "$rc"
python3 - "$LW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c["extensions"] = []
json.dump(c, open(p, "w"), indent=2)
PY
rm -r "$LW/.wiki"; git -C "$LW" add -A; git -C "$LW" commit -qm cfg >/dev/null 2>&1

echo "--- INDEX-BLURB ---"
python3 "$CORE/bin/wiki-fm" set "$LW/concepts/alpha.md" "description=Now about something else." >/dev/null 2>&1
git -C "$LW" add concepts/alpha.md
out=$(python3 "$LW/hooks/neighbor-scope.py" "$LW")
assert_contains "a changed description with an unchanged index row is flagged" \
  "INDEX-BLURB concepts/index.md lists concepts/alpha.md, whose description changed" "$out"
printf -- '- [Alpha](alpha.md) — Now about something else.\n' >> "$LW/concepts/index.md"
git -C "$LW" add concepts/index.md
assert "editing the row in the same change clears it" "INDEX_BLURB=0" \
  "$(python3 "$LW/hooks/neighbor-scope.py" "$LW" | grep INDEX_BLURB)"
git -C "$LW" commit -qm blurb >/dev/null 2>&1

echo "--- Neighbors-Left: trailer ---"
mk concepts/alpha.md Alpha "Now about something else." "Alpha is 43.5% of [beta](beta.md)."
git -C "$LW" commit -qam "alpha figure" >/dev/null 2>&1
assert_contains "a restated value nudges the linker" "NEIGHBOR concepts/beta.md links concepts/alpha.md" \
  "$(python3 "$LW/hooks/neighbor-scope.py" "$LW")"
mk concepts/alpha.md Alpha "Now about something else." "Alpha is 44.5% of [beta](beta.md)."
git -C "$LW" add concepts/alpha.md
assert_contains "the same change nudges while staged (no message yet)" "NEIGHBOR concepts/beta.md" \
  "$(python3 "$LW/hooks/neighbor-scope.py" "$LW")"
git -C "$LW" commit -qm "alpha figure again" -m "Neighbors-Left: concepts/beta.md" >/dev/null 2>&1
assert "a Neighbors-Left trailer quiets it" "NEIGHBORS=0" \
  "$(python3 "$LW/hooks/neighbor-scope.py" "$LW" | tail -1)"

echo "--- wiki fm stamp ---"
printf '\n\n' >> "$LW/concepts/beta.md"
out=$(python3 "$CORE/bin/wiki" --root "$LW" fm stamp concepts/beta.md 2>&1)
assert_contains "a whitespace-only change is not stamped" "body unchanged since HEAD" "$out"
assert "timestamp kept" "2026-01-01" "$(python3 "$CORE/bin/wiki-fm" get "$LW/concepts/beta.md" timestamp | sed 's/^[^:]*: //')"
printf 'A real new sentence.\n' >> "$LW/concepts/beta.md"
python3 "$CORE/bin/wiki" --root "$LW" fm stamp concepts/beta.md >/dev/null 2>&1
assert_contains "a real body change moves generated.at to now (legacy timestamp converted)" \
  "at: \"$(date -u +%Y-%m-%d)T" "$(grep '^generated:' "$LW/concepts/beta.md")"
assert "and the legacy timestamp is gone" "0" "$(grep -c '^timestamp:' "$LW/concepts/beta.md")"
git -C "$LW" checkout -q -- concepts/beta.md

echo "--- wiki lint --fix ---"
mk concepts/gamma.md Gamma "The third letter. More text." "Gamma links [alpha](alpha.md)."
git -C "$LW" add concepts/gamma.md
printf 'Added.\n' >> "$LW/concepts/alpha.md"
out=$(python3 "$CORE/bin/wiki" --root "$LW" lint --fix --dry-run 2>&1)
assert_contains "dry run names the index fix" "FIXED unindexed concepts/gamma.md -> concepts/index.md (dry run)" "$out"
assert "and changes nothing" "0" "$(grep -c gamma "$LW/concepts/index.md")"
out=$(python3 "$CORE/bin/wiki" --root "$LW" lint --fix 2>&1)
assert_contains "--fix adds the missing index row" "- [Gamma](gamma.md) — The third letter." "$(cat "$LW/concepts/index.md")"
assert_contains "and stamps the page whose body changed" "FIXED stamp concepts/alpha.md" "$out"
assert "the wiki then lints without UNINDEXED" "no" "$(bash "$LW/hooks/lint.sh" "$LW" 2>&1 | grep -q 'UNINDEXED' && echo yes || echo no)"

finish
