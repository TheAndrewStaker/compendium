#!/usr/bin/env bash
# meeting media transcription wrapper, companion-source extraction, immutable source staging.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- meeting media transcription wrapper ---"
MEDIA_TMP="$(mktemp -d)"
mkdir -p "$MEDIA_TMP/bin" "$MEDIA_TMP/out"
touch "$MEDIA_TMP/meeting.mp4"
cat > "$MEDIA_TMP/bin/ffmpeg" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MEDIA_TMP/bin/mlx_whisper" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$TRANSCRIBE_ARGS"
out=; name=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --output-dir) out=$2; shift 2 ;;
    --output-name) name=$2; shift 2 ;;
    *) shift ;;
  esac
done
for extension in txt vtt srt tsv json; do printf 'fixture\n' > "$out/$name.$extension"; done
EOF
chmod +x "$MEDIA_TMP/bin/ffmpeg" "$MEDIA_TMP/bin/mlx_whisper"
TRANSCRIBE_ARGS="$MEDIA_TMP/args" PATH="$(pathdir "$MEDIA_TMP/bin"):$PATH" \
  WIKI_TRANSCRIPTION_MODEL=/models/test WIKI_TRANSCRIPTION_LANGUAGE=en \
  WIKI_TRANSCRIPTION_ORIGIN=https://example.com/recordings/42 \
  bash "$CORE/skills/meeting-notes/scripts/transcribe-media.sh" \
  "$MEDIA_TMP/meeting.mp4" "$MEDIA_TMP/out" >/dev/null
assert_contains "transcriber receives configured model" "/models/test" "$(cat "$MEDIA_TMP/args")"
assert_contains "transcriber requests word timestamps" "--word-timestamps" "$(cat "$MEDIA_TMP/args")"
assert "transcriber emits wiki-ready VTT" "yes" "$([ -s "$MEDIA_TMP/out/meeting.vtt" ] && echo yes || echo no)"
assert "transcriber emits timestamp JSON" "yes" "$([ -s "$MEDIA_TMP/out/meeting.json" ] && echo yes || echo no)"
assert_contains "transcriber stamps source-media provenance" "source-media: meeting.mp4" "$(cat "$MEDIA_TMP/out/meeting.vtt")"
assert_contains "transcriber stamps source-path provenance" "source-path: $MEDIA_TMP/meeting.mp4" "$(cat "$MEDIA_TMP/out/meeting.vtt")"
assert_contains "transcriber stamps source-origin when given" "source-origin: https://example.com/recordings/42" "$(cat "$MEDIA_TMP/out/meeting.vtt")"
rm -rf "$MEDIA_TMP"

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
rm -rf "$STAGE_TMP"

finish
