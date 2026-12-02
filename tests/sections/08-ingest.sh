#!/usr/bin/env bash
# companion-source extraction, immutable source staging, the large-file rule.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- companion-source extraction ---"
COMP_TMP="$(mktemp -d)"
python3 - "$COMP_TMP" <<'PYEOF'
import base64, sys
d = sys.argv[1]
png = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
open(d + "/local.png", "wb").write(png)
open(d + "/note.html", "w").write(
    "<div><h1>Sync</h1></div>"
    '<div><img src="data:image/png;base64,' + base64.b64encode(png).decode() + '"></div>'
    "<div>A point &amp; an entity.</div>"
    "<ul><li>one</li><li>two</li></ul>"
    '<div><img src="local.png"></div>'
    '<div><img src="https://example.com/remote.png"></div>'
    '<div><img src="gone.png"></div>')
PYEOF
out=$(python3 "$CORE/skills/meeting-notes/scripts/extract-companion.py" \
  --html "$COMP_TMP/note.html" --out "$COMP_TMP/x" --label "9/14 Sync" 2>/dev/null)
text=$(cat "$COMP_TMP/x/9-14-sync.md")
assert_contains "extractor reports both embedded and local-file images" "images: 2" "$out"
assert "extractor slugifies the label" "yes" "$([ -f "$COMP_TMP/x/images/9-14-sync-01.png" ] && echo yes || echo no)"
assert "extractor decodes a data URI to real bytes" "yes" "$([ -s "$COMP_TMP/x/images/9-14-sync-01.png" ] && echo yes || echo no)"
assert "extractor copies a referenced local file" "yes" "$([ -s "$COMP_TMP/x/images/9-14-sync-02.png" ] && echo yes || echo no)"
assert_contains "image marker holds the position the image had in the text" "# Sync" "$text"
assert_contains "text keeps an in-place image marker" "[[image 1:" "$text"
assert_contains "remote images are named, not fetched" "remote, not fetched" "$text"
assert_contains "a missing local reference is named" "missing local file: gone.png" "$text"
assert_contains "entities are unescaped" "A point & an entity." "$text"
assert_contains "list items become one bullet per line" "- one
- two" "$text"
assert "raw markup does not reach the text" "0" "$(printf '%s' "$text" | grep -c '<div')"
python3 "$CORE/skills/meeting-notes/scripts/extract-companion.py" \
  --html "$COMP_TMP/note.html" --out "$COMP_TMP/y" --max-px 0 >/dev/null 2>&1
assert "--max-px 0 writes no readable copy" "0" "$(ls "$COMP_TMP/y/images" | grep -c '\.view\.')"
python3 "$CORE/skills/meeting-notes/scripts/extract-companion.py" --html "$COMP_TMP/none.html" \
  --out "$COMP_TMP/z" >/dev/null 2>&1; rc=$?
assert "a missing source file is a usage error" "2" "$rc"
printf '<p>text only</p>' > "$COMP_TMP/plain.html"
python3 "$CORE/skills/meeting-notes/scripts/extract-companion.py" --html "$COMP_TMP/plain.html" \
  --out "$COMP_TMP/p" >/dev/null 2>&1
assert "no images means no images directory" "no" "$([ -d "$COMP_TMP/p/images" ] && echo yes || echo no)"
rm -rf "$COMP_TMP"

echo "--- immutable source staging and provenance ledger ---"
STAGE_TMP="$(mktemp -d)"
mkdir -p "$STAGE_TMP/wiki"
printf 'trusted bytes, untrusted prose\n' > "$STAGE_TMP/input.txt"
python3 "$H/stage-source.py" --root "$STAGE_TMP/wiki" --source "$STAGE_TMP/input.txt" \
  --destination sources/2026-07-13-input.txt --source-ref fixture >/dev/null; rc=$?
assert "source staging succeeds" "0" "$rc"
expected_hash=$(shasum -a 256 "$STAGE_TMP/input.txt" | awk '{print $1}')
assert_contains "ledger records SHA-256" "$expected_hash" "$(cat "$STAGE_TMP/wiki/.compendium/ingest-ledger.jsonl")"
python3 "$H/stage-source.py" --root "$STAGE_TMP/wiki" --source "$STAGE_TMP/input.txt" \
  --destination sources/2026-07-13-input.txt --source-ref fixture >/dev/null; rc=$?
assert "identical restaging is idempotent" "0" "$rc"
assert "idempotent staging writes one ledger row" "1" "$(wc -l < "$STAGE_TMP/wiki/.compendium/ingest-ledger.jsonl" | tr -d ' ')"
printf 'different bytes\n' > "$STAGE_TMP/input.txt"
python3 "$H/stage-source.py" --root "$STAGE_TMP/wiki" --source "$STAGE_TMP/input.txt" \
  --destination sources/2026-07-13-input.txt >/dev/null 2>&1; rc=$?
assert "immutable staged path rejects replacement" "2" "$rc"
assert_contains "staged bytes remain unchanged" "trusted bytes" "$(cat "$STAGE_TMP/wiki/sources/2026-07-13-input.txt")"
assert "staging copies: the original stays where it was" "yes" "$([ -f "$STAGE_TMP/input.txt" ] && echo yes || echo no)"

echo "--- a file over large_file_mb never enters sources/; --media moves it to sources-media/ ---"
printf '{"large_file_mb": 0.001}\n' > "$STAGE_TMP/wiki/wiki.config.json"
head -c 4096 /dev/zero | tr '\0' 'x' > "$STAGE_TMP/big.mp4"
err=$(python3 "$H/stage-source.py" --root "$STAGE_TMP/wiki" --source "$STAGE_TMP/big.mp4" \
  --destination sources/big.mp4 2>&1 >/dev/null); rc=$?
assert "an oversized file is refused for sources/ (exit 3)" "3" "$rc"
assert_contains "and the refusal says to use --media" "--media" "$err"
assert "nothing was written to sources/" "no" "$([ -e "$STAGE_TMP/wiki/sources/big.mp4" ] && echo yes || echo no)"
python3 "$H/stage-source.py" --root "$STAGE_TMP/wiki" --source "$STAGE_TMP/big.mp4" \
  --destination sources-media/big.mp4 --media >/dev/null; rc=$?
assert "--media stages it" "0" "$rc"
assert "--media moves: the original is gone" "no" "$([ -e "$STAGE_TMP/big.mp4" ] && echo yes || echo no)"
assert "and the bytes are in sources-media/" "4096" "$(wc -c < "$STAGE_TMP/wiki/sources-media/big.mp4" | tr -d ' ')"
assert_contains "the ledger marks it machine-local" '"local_only":true' "$(tail -1 "$STAGE_TMP/wiki/.compendium/ingest-ledger.jsonl")"
printf 'x\n' > "$STAGE_TMP/small.txt"
python3 "$H/stage-source.py" --root "$STAGE_TMP/wiki" --source "$STAGE_TMP/small.txt" \
  --destination sources/big.mp4 --media >/dev/null 2>&1; rc=$?
assert "--media refuses a destination outside sources-media/" "2" "$rc"
rm -rf "$STAGE_TMP"

echo "--- lint refuses a large file in the commit (LARGE-FILE) ---"
LW="$(mktemp -d)/wiki"
mkdir -p "$LW/concepts"
printf -- '---\ntype: index\ntitle: Index\n---\n[c](concepts/a.md)\n' > "$LW/KNOWLEDGE.md"
printf -- '---\ntype: concept\ntitle: A\n---\nback to [index](../KNOWLEDGE.md)\n' > "$LW/concepts/a.md"
printf '{"large_file_mb": 0.001}\n' > "$LW/wiki.config.json"
git -C "$LW" init -q
git -C "$LW" -c user.name=t -c user.email=t@t add -A
git -C "$LW" -c user.name=t -c user.email=t@t commit -qm base >/dev/null
head -c 4096 /dev/zero | tr '\0' 'x' > "$LW/recording.mp4"
git -C "$LW" add recording.mp4
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$LW" 2>&1); rc=$?
assert "a staged file over the limit fails the gate" "1" "$rc"
assert_contains "and the gate names it" "LARGE-FILE recording.mp4" "$out"
git -C "$LW" rm -q --cached recording.mp4; mkdir -p "$LW/sources-media"; mv "$LW/recording.mp4" "$LW/sources-media/"
printf '/sources-media/\n' > "$LW/.gitignore"; git -C "$LW" add .gitignore
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$LW" 2>&1); rc=$?
assert "the same file in the gitignored sources-media/ passes" "0" "$rc"
printf '{"large_file_mb": 0}\n' > "$LW/wiki.config.json"; mv "$LW/sources-media/recording.mp4" "$LW/"
out=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$LW" 2>&1); rc=$?
assert "large_file_mb 0 disables the check" "0" "$rc"
rm -rf "$(dirname "$LW")"

echo "--- a page this change writes must carry type: (NO-TYPE, gated by no_type_changed) ---"
TW="$(mktemp -d)/wiki"
mkdir -p "$TW/concepts"
printf -- '---\ntype: index\ntitle: Index\n---\n[a](concepts/a.md) [old](concepts/old.md)\n' > "$TW/KNOWLEDGE.md"
printf -- '---\ntype: concept\ntitle: A\n---\nback to [index](../KNOWLEDGE.md)\n' > "$TW/concepts/a.md"
printf -- '---\ntitle: Old\n---\nlegacy, untyped. [index](../KNOWLEDGE.md)\n' > "$TW/concepts/old.md"
printf '{"advisory_budgets": {"no_type_changed": 0}}\n' > "$TW/wiki.config.json"
git -C "$TW" init -q
git -C "$TW" -c user.name=t -c user.email=t@t add -A
git -C "$TW" -c user.name=t -c user.email=t@t commit -qm base --no-verify >/dev/null
printf -- '---\ntype: concept\ntitle: A\n---\nedited. back to [index](../KNOWLEDGE.md)\n' > "$TW/concepts/a.md"
git -C "$TW" add concepts/a.md
out=$(WIKI_CHECK_INDEX=1 WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$TW" 2>&1); rc=$?
assert "an untouched legacy untyped page never blocks another commit" "0" "$rc"
assert_contains "but a full lint still reports it" "NO type: concepts/old.md" \
  "$(WIKI_CHECK_INDEX=1 bash "$H/lint.sh" "$TW" 2>&1)"
printf -- '---\ntitle: B\n---\nnew. [index](../KNOWLEDGE.md)\n' > "$TW/concepts/b.md"
printf -- '---\ntype: index\ntitle: Index\n---\n[a](concepts/a.md) [old](concepts/old.md) [b](concepts/b.md)\n' > "$TW/KNOWLEDGE.md"
git -C "$TW" add concepts/b.md KNOWLEDGE.md
out=$(WIKI_CHECK_INDEX=1 WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$TW" 2>&1); rc=$?
assert "a new untyped page in the commit fails the gate" "1" "$rc"
assert_contains "and the gate names it with the fix" "NO-TYPE concepts/b.md (written in this change; add type:" "$out"
assert "the legacy page is not named as this change's" "0" "$(printf '%s\n' "$out" | grep -c 'NO-TYPE concepts/old.md')"
printf -- '---\ntype: concept\ntitle: B\n---\nnew. [index](../KNOWLEDGE.md)\n' > "$TW/concepts/b.md"
git -C "$TW" add concepts/b.md
out=$(WIKI_CHECK_INDEX=1 WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$TW" 2>&1); rc=$?
assert "adding type: clears it" "0" "$rc"
rm -rf "$(dirname "$TW")"

finish
