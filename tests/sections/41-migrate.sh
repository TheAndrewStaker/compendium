#!/usr/bin/env bash
# wiki-migrate from every engine era a real wiki may still carry, through the same steps the
# migrate skill runs: check -> start -> worktrack setup -> apply -> verify. Each era's wiki is
# built with that era's own engine (git archive of a historical commit), holds the pages that
# broke earlier migrations (a Windows path, a citation with section numbers, a non-ASCII title,
# an initiative), and must verify with every check PASS. Then a tampered migration must FAIL.
# Sourced setup (tests/lib.sh) gives ROOT, CORE, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

WTBIN="$ROOT/plugins/compendium-worktrack/bin/worktrack"
M() { python3 "$CORE/bin/wiki-migrate" "$@"; }

build() { # build <ref> <wiki>: a wiki whose engine is the one at <ref>
  local ref=$1 w=$2 old; old="$(mktemp -d)/old"; mkdir -p "$old" "$w"
  git -C "$ROOT" archive "$ref" hooks bin 2>/dev/null | tar -x -C "$old"
  if [ -f "$old/bin/wiki-vendor" ]; then
    python3 "$old/bin/wiki-vendor" --install "$w" >/dev/null 2>&1
  else   # before wiki-vendor (era A): the setup skill copied hooks/ by hand
    mkdir -p "$w/hooks"
    for f in "$old"/hooks/*; do
      case "$(basename "$f")" in hooks.json|auto-commit.sh|session-status.sh) ;; *) cp "$f" "$w/hooks/" ;; esac
    done
  fi
  rm -rf "$(dirname "$old")"
  mkdir -p "$w/concepts" "$w/initiatives" "$w/sources" "$w/entities"
  printf -- '---\ntype: index\ntitle: K\ntimestamp: 2026-01-01\n---\n[a](concepts/a.md) [b](concepts/b.md) [i](initiatives/index.md) [s](STATE.md) [z](entities/zed.md)\n' > "$w/KNOWLEDGE.md"
  # An empty source list, and an entity an initiative names without linking (the initiative
  # folders are scanned once work tracking is set up, so the base must be judged that way too).
  printf -- '---\ntype: entity\ntitle: Zedcorp\ntimestamp: 2026-01-01\nsynthesized_from: []\n---\nAn entity [k](../KNOWLEDGE.md).\n' > "$w/entities/zed.md"
  printf -- '---\ntype: state\ntitle: S\ntimestamp: 2026-01-01\n---\nFocus.\n' > "$w/STATE.md"
  printf 'raw\n' > "$w/sources/s.md"
  cat > "$w/concepts/a.md" <<'EOF'
---
type: concept
title: Café — a non-ASCII title
timestamp: 2026-02-01
reviewed: 2026-02-03
synthesized_from:
  - ../sources/s.md
  - C:\dev\other-repo\docs\NOTES.md
  - "Manual sections 3.2.1, 19.3, 19.8.3.3 + forum thread"
---
See [b](b.md).
EOF
  printf -- '---\ntype: concept\ntitle: B: a title strict YAML rejects\ntimestamp: 2026-02-02\nsynthesized_from: [a.md, https://example.com/b]\n---\nSee [a](a.md).\n' > "$w/concepts/b.md"
  printf -- '- [A](a.md)\n' > "$w/initiatives/index.md"
  printf -- '---\ntype: initiative\ntitle: A\ntimestamp: 2026-01-01\nassignment_kind: self\nassignment_status: active\nnext: ship it\nwaiting_on: none\n---\nbody [i](index.md), for Zedcorp\n' > "$w/initiatives/a.md"
  printf '/.auto-commit-failed\n/.push-failed\n__pycache__/\n' > "$w/.gitignore"
  # Drift on, and the wiki last edited days after its pages' dates: a migration commit that
  # counted as an edit would make every page drift (it once did, on 235 real pages).
  python3 -c "import json,os,sys; p=sys.argv[1]; c=json.load(open(p)) if os.path.isfile(p) else {}; c['timestamp_drift_days']=30; json.dump(c,open(p,'w'),indent=2)" "$w/wiki.config.json"
  git -C "$w" init -q; git -C "$w" config user.name t; git -C "$w" config user.email t@t
  git -C "$w" config core.hooksPath hooks
  git -C "$w" add -A
  GIT_AUTHOR_DATE=2026-02-05T12:00:00 GIT_COMMITTER_DATE=2026-02-05T12:00:00 \
    git -C "$w" commit -qm "wiki on the old engine" --no-verify
}
drift() { python3 "$CORE/hooks/timestamp-drift.py" "$1" | sed -n 's/^DRIFT=//p'; }

migrate() { # migrate <label> <ref>
  local label=$1 ref=$2 w out
  w="$(mktemp -d)/wiki"; build "$ref" "$w"
  local drift0; drift0=$(drift "$w")
  out=$(M check "$w" 2>&1)
  assert_contains "[$label] check names the work-tracking step" "set up worktrack" "$out"
  M start "$w" >/dev/null 2>&1
  out=$(M apply "$w" 2>&1); rc=$?
  assert "[$label] apply waits for work tracking (exit 3)" "3" "$rc"
  WIKI_CORE_LIB="$CORE/hooks" python3 "$WTBIN" setup --stage --root "$w" >/dev/null 2>&1
  python3 "$CORE/bin/wiki-vendor" --install "$w" >/dev/null 2>&1
  python3 "$WTBIN" setup --finish --root "$w" >/dev/null 2>&1
  out=$(M apply "$w" 2>&1); rc=$?
  assert "[$label] apply succeeds through the gate" "0" "$rc"
  [ "$rc" = 0 ] || printf '%s\n' "$out" | tail -15
  out=$(M verify "$w" 2>&1); rc=$?
  assert "[$label] every verify check passes" "0" "$rc"
  [ "$rc" = 0 ] || printf '%s\n' "$out" | grep -E '^\| |^- ' | head -20
  assert_contains "[$label] the Windows path survives as one source" 'resource: "C:\\dev\\other-repo\\docs\\NOTES.md"' \
    "$(cat "$w/concepts/a.md")"
  assert "[$label] the migration commits are not edits: drift unchanged" "$drift0" "$(drift "$w")"
  assert "[$label] the last-commit checks skip a migration commit" "NEIGHBORS=0 RUBBER-STAMP=0" \
    "$(python3 "$CORE/hooks/neighbor-scope.py" "$w" | tail -1) $(python3 "$CORE/hooks/rubber-stamp.py" "$w" | tail -1)"
  assert_contains "[$label] the colon title is quoted, so the page parses" 'title: "B: a title strict YAML rejects"' "$(cat "$w/concepts/b.md")"
  assert "[$label] no legacy key is left" "0" "$(grep -rlE '^(timestamp|reviewed|synthesized_from):' "$w/concepts" "$w/entities" | wc -l | tr -d ' ')"
  rm -rf "$(dirname "$w")"
}

ERA_A_EARLY=$(git -C "$ROOT" log --reverse --format=%h --diff-filter=A -- hooks/pre-commit | head -1)
ERA_A_LATE=$(git -C "$ROOT" rev-parse --short cec28d3^)
ERA_B=686ee02
for spec in "A-early:$ERA_A_EARLY" "A-late:$ERA_A_LATE" "B:$ERA_B" "C:v0.1.0-pre.4" "D:pre-split"; do
  label=${spec%%:*}; ref=${spec#*:}
  if git -C "$ROOT" cat-file -e "$ref^{commit}" 2>/dev/null; then
    echo "--- era $label ($ref) ---"
    migrate "$label" "$ref"
  else
    echo "SKIP  era $label: $ref is not in this clone's history"
  fi
done

echo "--- --worktree: the wiki's own checkout is left alone ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
git -C "$w" config core.hooksPath "$w/hooks"     # an absolute gate path, as some setups have
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['agent_commit_guard']=True; json.dump(c,open(p,'w'),indent=2)" "$w/wiki.config.json"
printf '\nThe board comes from [hooks/board.py](../hooks/board.py), run as `hooks/board.py`.\n' >> "$w/entities/zed.md"
printf '\nRegenerate with `hooks/board.py`.\n' >> "$w/STATE.md"
git -C "$w" commit -qam "agent commit guard on; a page links an engine file" --no-verify
head0=$(git -C "$w" rev-parse HEAD)
out=$(M start "$w" --worktree 2>&1)
wt=$(printf '%s\n' "$out" | sed -n 's/.* dir=//p')
assert "start prints the worktree dir" "$(dirname "$w")/wiki-migrate-$(date +%F)" "$wt"
WIKI_CORE_LIB="$CORE/hooks" python3 "$WTBIN" setup --stage --root "$wt" >/dev/null 2>&1
python3 "$CORE/bin/wiki-vendor" --install "$wt" >/dev/null 2>&1
out=$(CLAUDECODE=1 python3 "$WTBIN" setup --finish --root "$wt" 2>&1)
assert_contains "finish repoints a link to a moved engine file" "RELINKED entities/zed.md" "$out"
assert_contains "to the file's new place" "[.wiki/ext/worktrack/board.py](../.wiki/ext/worktrack/board.py)" \
  "$(cat "$wt/entities/zed.md")"
assert "and commits it with the setup" "" "$(git -C "$wt" status --porcelain)"
out=$(CLAUDECODE=1 M apply "$wt" 2>&1); rc=$?
assert "apply succeeds in the worktree, from an agent shell under the commit guard" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | tail -15
out=$(M verify "$wt" 2>&1); rc=$?
assert "every verify check passes in the worktree" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | grep -E '^\| |^- ' | head -20
assert_contains "the repointed link is listed, not judged" "link to a moved engine file: entities/zed.md" "$out"
assert "the wiki's branch did not move" "$(git -C "$w" symbolic-ref --short HEAD 2>/dev/null) $head0" \
  "$(git -C "$w" symbolic-ref --short HEAD) $(git -C "$w" rev-parse HEAD)"
assert "the wiki's gate path is untouched" "$w/hooks" "$(git -C "$w" config core.hooksPath)"
assert "the wiki's files are untouched" "" "$(git -C "$w" status --porcelain)"
assert "the worktree's gate is its own hooks/" "hooks" "$(git -C "$wt" config core.hooksPath)"
git -C "$w" worktree remove --force "$wt"; rm -rf "$(dirname "$w")"

echo "--- a migration that changed a page's text fails verify ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
M start "$w" >/dev/null 2>&1
WIKI_CORE_LIB="$CORE/hooks" python3 "$WTBIN" setup --stage --root "$w" >/dev/null 2>&1
python3 "$CORE/bin/wiki-vendor" --install "$w" >/dev/null 2>&1
python3 "$WTBIN" setup --finish --root "$w" >/dev/null 2>&1
M apply "$w" >/dev/null 2>&1
printf 'A line nobody asked for.\n' >> "$w/concepts/b.md"
git -C "$w" add -A; git -C "$w" commit -qm "tamper" --no-verify
out=$(M verify "$w" 2>&1); rc=$?
assert "verify exits 1" "1" "$rc"
assert_contains "naming the bodies check" "| bodies | FAIL |" "$out"
assert_contains "and the page" "- concepts/b.md" "$out"
out=$(M apply "$w" 2>&1); rc=$?
assert "apply on a finished migration refuses" "1" "$rc"
assert_contains "and points at verify" "already applied" "$out"
rm -rf "$(dirname "$w")"

# Helpers for the cases below: the skill's work-tracking step, and folding a change into the
# migration's own commit (so drift, which skips that commit, cannot be what notices it).
setup_wt() {
  WIKI_CORE_LIB="$CORE/hooks" python3 "$WTBIN" setup --stage --root "$1" >/dev/null 2>&1
  python3 "$CORE/bin/wiki-vendor" --install "$1" >/dev/null 2>&1
  python3 "$WTBIN" setup --finish --root "$1" >/dev/null 2>&1
}
amend() { git -C "$1" commit -qa --amend --no-edit --no-verify; }
edit() { python3 -c "import sys; p=sys.argv[1]; t=open(p,encoding='utf-8').read(); assert sys.argv[2] in t, sys.argv[2]; open(p,'w',encoding='utf-8',newline='\n').write(t.replace(sys.argv[2], sys.argv[3]))" "$@"; }

echo "--- verify catches a lost value, a lost STATE line and a lost non-page file ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
printf 'raw text\n' > "$w/sources/t.txt"; printf '\nKeep this line.\n' >> "$w/STATE.md"
git -C "$w" add -A; git -C "$w" commit -qm "more" --no-verify
M start "$w" >/dev/null 2>&1; setup_wt "$w"; M apply "$w" >/dev/null 2>&1
edit "$w/concepts/b.md" "a title strict YAML rejects" "a changed title"
edit "$w/STATE.md" "Keep this line." ""
git -C "$w" rm -q sources/t.txt; amend "$w"
out=$(M verify "$w" 2>&1); rc=$?
assert "verify exits 1" "1" "$rc"
assert_contains "a changed title fails frontmatter" "concepts/b.md: value of title changed" "$out"
assert_contains "a removed STATE line fails bodies" "STATE.md: 1 line(s) removed" "$out"
assert_contains "a removed raw source fails files" "removed sources/t.txt" "$out"
rm -rf "$(dirname "$w")"

echo "--- apply runs only on the migration branch ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"; main=$(git -C "$w" rev-parse --abbrev-ref HEAD)
M start "$w" >/dev/null 2>&1; setup_wt "$w"; git -C "$w" checkout -q "$main"
before=$(git -C "$w" rev-parse HEAD)
out=$(M apply "$w" 2>&1); rc=$?
assert "apply on another branch exits 1" "1" "$rc"
assert_contains "and names the migration branch" "only on the migration branch (migrate/" "$out"
assert "and commits nothing there" "$before" "$(git -C "$w" rev-parse HEAD)"
rm -rf "$(dirname "$w")"

echo "--- a gate refusal: fix what it names, apply again, verify passes ---"
if python3 -c "import yaml" 2>/dev/null; then
  w="$(mktemp -d)/wiki"; build pre-split "$w"
  # A title that starts with a quoted phrase is not valid YAML and the conversion's quoting
  # (for ': ') does not cover it; once apply converts the page, the gate refuses it.
  printf -- '---\ntype: concept\ntitle: "Last" theory standing\ntimestamp: 2026-02-01\n---\nSee [a](a.md).\n' > "$w/concepts/c.md"
  printf 'See [c](concepts/c.md).\n' >> "$w/KNOWLEDGE.md"
  git -C "$w" add -A; GIT_COMMITTER_DATE=2026-02-05T12:00:00 git -C "$w" commit -qm "c" --no-verify
  drift0=$(drift "$w")
  M start "$w" >/dev/null 2>&1; setup_wt "$w"
  out=$(M apply "$w" 2>&1); rc=$?
  assert "apply stops at the gate" "1" "$rc"
  assert_contains "naming the page" "concepts/c.md" "$out"
  assert_contains "and saying to apply again, not commit by hand" "do not commit by hand" "$out"
  edit "$w/concepts/c.md" 'title: "Last" theory standing' "title: '\"Last\" theory standing'"
  out=$(M apply "$w" 2>&1); rc=$?
  assert "apply after the fix succeeds" "0" "$rc"
  [ "$rc" = 0 ] || printf '%s\n' "$out" | tail -8
  out=$(M verify "$w" 2>&1); rc=$?
  assert "and verify passes (the fix changed the quoting, not the value)" "0" "$rc"
  [ "$rc" = 0 ] || printf '%s\n' "$out" | grep -E '^\| |^- ' | head -12
  base=$(head -1 "$(git -C "$w" rev-parse --absolute-git-dir)/compendium-migrate")
  assert "every commit on the branch is the migration's or setup's" "" \
    "$(git -C "$w" log --format=%s "$base..HEAD" | grep -vE '^(Migrate: |Set up work tracking)')"
  assert "and the conversion has its own commit (not folded into the engine's)" "1" \
    "$(git -C "$w" log --format=%s "$base..HEAD" | grep -c '^Migrate: frontmatter to OKF')"
  out=$(M apply "$w" 2>&1); rc=$?
  assert "so a further apply says it is done" "1" "$rc"
  assert "and drift is unchanged" "$drift0" "$(drift "$w")"
  rm -rf "$(dirname "$w")"
else
  echo "SKIP  gate-refusal recovery: PyYAML is not installed"
fi

echo "--- pages verify must not miss or misjudge: a non-ASCII name, bytes that are not UTF-8, both date names ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
printf -- '---\ntype: concept\ntitle: Caf\xc3\xa9\ntimestamp: 2026-02-01\n---\nAccented name. See [a](a.md).\n' > "$w/concepts/café.md"
printf -- '---\ntype: concept\ntitle: Latin\ntimestamp: 2026-02-01\n---\nCaf\xe9 in Latin-1. See [a](a.md).\n' > "$w/concepts/latin.md"
printf -- '---\ntype: concept\ntitle: Both\ntimestamp: 2026-02-01\ngenerated: {by: "x", at: "2026-02-01"}\n---\nSee [a](a.md).\n' > "$w/concepts/both.md"
printf -- '---\ntype: concept\ntitle: Rich\nsynthesized_from:\n  - path: ../sources/s.md\n    note: pages 3-9\n  - a.md\n---\nSee [a](a.md).\n' > "$w/concepts/rich.md"
printf 'See [c](concepts/café.md), [l](concepts/latin.md), [b](concepts/both.md), [r](concepts/rich.md).\n' >> "$w/KNOWLEDGE.md"
git -C "$w" add -A; git -C "$w" commit -qm "edge pages" --no-verify
M start "$w" >/dev/null 2>&1; setup_wt "$w"
out=$(M apply "$w" 2>&1); rc=$?
assert "apply succeeds" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | tail -8
assert_contains "the non-UTF-8 page is left for a person" "SKIPPED okf concepts/latin.md" "$out"
base=$(head -1 "$(git -C "$w" rev-parse --absolute-git-dir)/compendium-migrate")
assert "and its bytes are unchanged" "$(git -C "$w" rev-parse "$base:concepts/latin.md")" \
  "$(git -C "$w" rev-parse "HEAD:concepts/latin.md")"
assert_contains "the non-ASCII page is converted" "generated:" "$(cat "$w/concepts/café.md")"
assert_contains "a structured synthesized_from is left for a person" "note: pages 3-9" "$(cat "$w/concepts/rich.md")"
assert "and nothing is left staged or modified (the shared index follows the commits)" "" "$(git -C "$w" status --porcelain)"
out=$(M verify "$w" 2>&1); rc=$?
assert "verify passes (a page with both date names is left alone, and that is no loss)" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | grep -E '^\| |^- ' | head -12
edit "$w/concepts/café.md" "Accented name." "Accented name, changed."; amend "$w"
out=$(M verify "$w" 2>&1); rc=$?
assert "a changed non-ASCII page fails verify" "1" "$rc"
assert_contains "naming it" "concepts/café.md" "$out"
rm -rf "$(dirname "$w")"

echo "--- a marker from an abandoned run vouches for nothing ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
gd=$(git -C "$w" rev-parse --absolute-git-dir)
printf 'okf\n0000\nmigrate/old\n' > "$gd/compendium-migrate-stopped"
M start "$w" >/dev/null 2>&1
assert "start clears an earlier run's marker" "no" "$([ -e "$gd/compendium-migrate-stopped" ] && echo yes || echo no)"
setup_wt "$w"
base=$(head -1 "$gd/compendium-migrate")
printf 'okf\n%s\nmigrate/another\n' "$base" > "$gd/compendium-migrate-stopped"
printf 'raw\n' > "$w/sources/wip.txt"
out=$(M apply "$w" 2>&1); rc=$?
assert "a marker for another branch does not let apply take a foreign change" "1" "$rc"
rm -f "$w/sources/wip.txt" "$gd/compendium-migrate-stopped"
out=$(M apply "$w" 2>&1); rc=$?
assert "a clean apply then runs both steps" "0" "$rc"
assert_contains "including the engine refresh" "COMMIT engine" "$out"
rm -rf "$(dirname "$w")"

echo "--- verify catches values the conversion itself would drop ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
printf -- '---\ntype: concept\ntitle: Two\nsynthesized_from:\n  - a.md\n  - b.md\n---\nSee [a](a.md).\n' > "$w/concepts/two.md"
printf 'See [t](concepts/two.md).\n' >> "$w/KNOWLEDGE.md"
git -C "$w" add -A; git -C "$w" commit -qm two --no-verify
M start "$w" >/dev/null 2>&1; setup_wt "$w"; M apply "$w" >/dev/null 2>&1
edit "$w/concepts/two.md" '  - resource: "b.md"' ""; amend "$w"
out=$(M verify "$w" 2>&1); rc=$?
assert "a source dropped from the converted list fails verify" "1" "$rc"
assert_contains "naming the page" "concepts/two.md" "$out"
rm -rf "$(dirname "$w")"

echo "--- apply refuses a change it did not make ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
M start "$w" >/dev/null 2>&1; setup_wt "$w"
printf 'raw\n' > "$w/sources/wip.txt"
before=$(git -C "$w" rev-parse HEAD)
out=$(M apply "$w" 2>&1); rc=$?
assert "apply with another session's file in the tree exits 1" "1" "$rc"
assert_contains "saying it commits only its own work" "commits only its own work" "$out"
assert "and commits nothing" "$before" "$(git -C "$w" rev-parse HEAD)"
assert "and leaves the file" "raw" "$(cat "$w/sources/wip.txt")"
rm -rf "$(dirname "$w")"

echo "--- in place, under the agent commit guard: apply and verify both commit ---"
w="$(mktemp -d)/wiki"; build pre-split "$w"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['agent_commit_guard']=True; json.dump(c,open(p,'w'),indent=2)" "$w/wiki.config.json"
git -C "$w" commit -qam guard --no-verify
M start "$w" >/dev/null 2>&1; setup_wt "$w"
out=$(CLAUDECODE=1 M apply "$w" 2>&1); rc=$?
assert "apply in an agent shell with the guard on" "0" "$rc"
out=$(CLAUDECODE=1 M verify "$w" 2>&1); rc=$?
assert "verify too (its gate probe commits)" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | grep -E '^\| |^- ' | head -12
rm -rf "$(dirname "$w")"

finish
