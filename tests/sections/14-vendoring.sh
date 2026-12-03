#!/usr/bin/env bash
# vendored engine manifest and drift, wiki orphans, vendored tools resolving their own wiki.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- vendored engine: the manifest is current, and drift is visible ---"
assert "the committed manifest matches the tree" "0" \
  "$(python3 "$CORE/bin/wiki-vendor" --check >/dev/null 2>&1; echo $?)"
VD="$(mktemp -d)/w"
mkdir -p "$VD"/{entities,concepts,notes,analyses,sources}
printf -- '---\ntype: notes\ntitle: t\n---\nbody\n' > "$VD/notes/a.md"
git -C "$VD" init -q 2>/dev/null || (mkdir -p "$VD" && git -C "$VD" init -q)
git -C "$VD" add -A
git -C "$VD" -c user.name=t -c user.email=t@t commit -qm c1
python3 "$CORE/bin/wiki-vendor" --install "$VD" >/dev/null
assert "a fresh install reports no drift" "VENDOR=0/0/ok" \
  "$(python3 "$VD/hooks/vendor-check.py" "$VD" | tail -1)"
assert "wiki-links is vendored too" "yes" \
  "$([ -f "$VD/bin/wiki-links" ] && echo yes || echo no)"
# the partial-copy case: a checker the manifest promises is simply absent
rm "$VD/hooks/graph-check.py"
vc=$(python3 "$VD/hooks/vendor-check.py" "$VD")
assert_contains "a missing vendored file is named" "VENDOR-MISSING hooks/graph-check.py" "$vc"
assert "and counted" "VENDOR=1/0/drift" "$(printf '%s\n' "$vc" | tail -1)"
bash "$VD/hooks/lint.sh" "$VD" >/dev/null 2>&1
assert "lint refuses to run rather than printing a '?' counter" "2" "$?"
python3 "$CORE/bin/wiki-vendor" --install "$VD" >/dev/null
printf '\n# local edit\n' >> "$VD/hooks/wikilib.py"
assert "a locally edited vendored file is flagged" "VENDOR=0/1/drift" \
  "$(python3 "$VD/hooks/vendor-check.py" "$VD" | tail -1)"
# content comparison against a plugin copy: a temp plugin root, so the real repo is untouched
UP="$(dirname "$VD")/up"; mkdir -p "$UP/.claude-plugin"
cp -R "$CORE/hooks" "$CORE/bin" "$UP/"; cp "$CORE/.claude-plugin/plugin.json" "$UP/.claude-plugin/"
python3 "$CORE/bin/wiki-vendor" --install "$VD" >/dev/null
assert "in step with the plugin" "VENDOR=0/0/ok" \
  "$(CLAUDE_PLUGIN_ROOT="$UP" python3 "$VD/hooks/vendor-check.py" "$VD" | tail -1)"
printf '\n# upstream change\n' >> "$UP/hooks/orphans.py"
vc=$(CLAUDE_PLUGIN_ROOT="$UP" python3 "$VD/hooks/vendor-check.py" "$VD")
assert_contains "a plugin change the wiki lacks is named" "VENDOR-BEHIND hooks/orphans.py" "$vc"
assert "and the state is behind, with no drift" "VENDOR=0/0/behind" "$(printf '%s\n' "$vc" | tail -1)"
printf '{"plugin_root": "%s"}\n' "$UP" > "$VD/wiki.config.json"
assert_contains "plugin_root in the config finds it without the hook env" "VENDOR-BEHIND hooks/orphans.py" \
  "$(python3 "$VD/hooks/vendor-check.py" "$VD")"
printf '\n# local fix\n' >> "$VD/hooks/graph-check.py"
assert_contains "a local edit is named as one to upstream" "VENDOR-AHEAD hooks/graph-check.py" \
  "$(python3 "$VD/hooks/vendor-check.py" "$VD")"
rm "$VD/wiki.config.json"
assert "a wiki with no manifest is not an error" "VENDOR=-" \
  "$(rm "$VD/hooks/VENDOR.manifest"; python3 "$VD/hooks/vendor-check.py" "$VD" | tail -1)"
rm -rf "$(dirname "$VD")"

echo "--- wiki orphans lists gated orphans and exempt unlinked pages ---"
OW="$(mktemp -d)/wiki"; mkdir -p "$OW"/{notes,sources}
printf -- '---\ntype: index\ntitle: Map\n---\n[linked](notes/linked.md)\n' > "$OW/KNOWLEDGE.md"
printf -- '---\ntype: notes\ntitle: Linked\n---\nbody\n' > "$OW/notes/linked.md"
printf -- '---\ntype: notes\ntitle: Alone\n---\nbody\n' > "$OW/notes/alone.md"
printf -- 'raw\n' > "$OW/sources/raw.md"
git -C "$OW" init -q && git -C "$OW" add -A >/dev/null 2>&1
orph=$(python3 "$CORE/bin/wiki" --root "$OW" orphans --all 2>&1); rc=$?
assert "wiki orphans exits 1 on a gated orphan" "1" "$rc"
assert_contains "wiki orphans names the orphan" "notes/alone.md" "$orph"
assert_contains "wiki orphans lists the exempt unlinked page" "sources/raw.md" "$orph"
assert "wiki orphans does not list a linked page" "0" "$(printf '%s\n' "$orph" | grep -c 'notes/linked.md')"
git -C "$OW" rm -qf notes/alone.md >/dev/null 2>&1
python3 "$CORE/bin/wiki" --root "$OW" orphans >/dev/null 2>&1
assert "wiki orphans exits 0 with none" "0" "$?"
rm -rf "$(dirname "$OW")"

echo "--- a vendored tool resolves its own wiki, not an inherited WIKI_ROOT ---"
VW="$(mktemp -d)/wiki"; mkdir -p "$VW"/{bin,hooks,notes}
cp "$CORE/bin/wiki-query" "$VW/bin/"; cp "$H/wikilib.py" "$VW/hooks/"
printf -- '{}\n' > "$VW/wiki.config.json"
printf -- '---\ntype: notes\ntitle: Zebrafinch page\n---\nzebrafinch\n' > "$VW/notes/z.md"
git -C "$VW" init -q && git -C "$VW" add -A >/dev/null 2>&1
vq=$(WIKI_ROOT="$W" python3 "$VW/bin/wiki-query" zebrafinch 2>&1)
assert_contains "vendored wiki-query searches its own wiki" "notes/z.md" "$vq"
assert "vendored wikilib resolves its own wiki" "$VW" "$(cd / && WIKI_ROOT="$W" python3 -c "import sys; sys.path.insert(0, '$VW/hooks'); import wikilib; print(wikilib.resolve_root().replace(chr(92), '/'))")"
rm -rf "$(dirname "$VW")"

echo "--- a wiki's own post-commit hook is kept as post-commit.local and still runs ---"
PW="$(mktemp -d)/wiki"; python3 "$CORE/bin/wiki-scaffold" "$PW" >/dev/null 2>&1
git -C "$PW" init -q; git -C "$PW" config user.name t; git -C "$PW" config user.email t@t
git -C "$PW" config core.hooksPath hooks
printf '#!/bin/sh\necho own >> "$(git rev-parse --show-toplevel)/own.log"\n' > "$PW/hooks/post-commit"; chmod +x "$PW/hooks/post-commit"
printf 'own.log\n' >> "$PW/.gitignore"
sed -i.bak '/hooks\/post-commit$/d' "$PW/hooks/VENDOR.manifest"; rm -f "$PW/hooks/VENDOR.manifest.bak"   # an engine that shipped none
out=$(python3 "$CORE/bin/wiki-vendor" --install "$PW" 2>&1); rc=$?
assert "the refresh succeeds" "0" "$rc"
assert_contains "and says where the wiki's hook went" "VENDOR-KEPT hooks/post-commit" "$out"
assert "the wiki's hook is intact beside the engine's" "own" "$(grep -o own "$PW/hooks/post-commit.local" | head -1)"
git -C "$PW" add -A; git -C "$PW" commit -qm one --no-verify
assert "the engine's hook runs the wiki's own after a commit" "own" "$(cat "$PW/own.log" 2>/dev/null)"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$PW" 2>&1)
assert "a second refresh leaves both alone" "0" "$(printf '%s' "$out" | grep -c VENDOR-KEPT)"
rm -rf "$(dirname "$PW")"

finish
