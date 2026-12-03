#!/usr/bin/env bash
# Time the end-of-turn hook (auto-commit.sh, the Stop hook) on a copy of a real wiki, so the
# per-turn cost of committing between turns can be compared across plugin versions.
#
# Usage: bench-stop-hook.sh [--refresh] WIKI [RUNS]     (RUNS default 5)
#
# Clones WIKI to a temp dir (WIKI itself is never touched), gives the clone a local bare
# 'origin' with auto_push on, and runs this checkout's Stop hook RUNS times in each case:
#   clean   nothing changed this turn
#   edit    one content page gained a line (the hook commits it, then pushes)
# Prints min / median / max wall milliseconds per case, and the plugin commit measured.
# --refresh first brings the clone's vendored engine (and the work-tracking payload, when the
# wiki has it) up to this checkout, so the gate measured is this checkout's, not the wiki's.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/plugins/compendium/hooks/auto-commit.sh"
REFRESH=0; [ "${1:-}" = --refresh ] && { REFRESH=1; shift; }
SRC="${1:?usage: bench-stop-hook.sh [--refresh] WIKI [RUNS]}"; RUNS="${2:-5}"
SRC="$(cd "$SRC" && pwd)"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
git clone -q --no-hardlinks "$SRC" "$TMP/wiki"
git clone -q --bare "$TMP/wiki" "$TMP/origin.git"
W="$TMP/wiki"
git -C "$W" remote set-url origin "$TMP/origin.git"
git -C "$W" fetch -q origin && git -C "$W" branch -q -u "origin/$(git -C "$W" symbolic-ref --short HEAD)"
git -C "$W" config user.name bench; git -C "$W" config user.email bench@localhost
git -C "$W" config core.hooksPath hooks
python3 - "$W/wiki.config.json" <<'PY'
import json, os, sys
p = sys.argv[1]
c = json.load(open(p)) if os.path.isfile(p) else {}
c["auto_push"] = True
json.dump(c, open(p, "w"), indent=2)
PY
WIKI_COMMIT=1 git -C "$W" commit -qam "bench: auto_push on" --no-verify
git -C "$W" push -q
if [ "$REFRESH" = 1 ]; then
  # CLAUDECODE unset in the subshell, not with `env -u`: on Windows `env` cannot start the
  # python3 that Git Bash resolves (an app-execution alias), so "env python3" fails there.
  ( unset CLAUDECODE; cd "$W" && python3 "$ROOT/plugins/compendium/bin/wiki-vendor" --install "$W" >/dev/null \
    && if [ -d .wiki/ext/worktrack ]; then
         python3 "$ROOT/plugins/compendium-worktrack/bin/worktrack" setup --stage --root "$W" >/dev/null \
         && python3 "$ROOT/plugins/compendium-worktrack/bin/worktrack" setup --finish --root "$W" >/dev/null
       else python3 bin/wiki-commit -m "bench: refresh engine" --all >/dev/null; fi ) \
    || { echo "refresh failed"; exit 1; }
  git -C "$W" push -q
fi

PAGE=$(cd "$W" && git ls-files '*/*.md' | grep -vE '(^|/)index\.md$|^journal/' \
  | while read -r f; do grep -qm1 '^type:' "$f" 2>/dev/null && { echo "$f"; break; }; done)
PAYLOAD='{"hook_event_name":"Stop","stop_hook_active":false,"transcript_path":""}'

now_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }
run() { # run <case>: one hook invocation, prints wall ms
  local t0 t1
  [ "$1" = edit ] && printf '\nbench line %s\n' "$RANDOM" >> "$W/$PAGE"
  t0=$(now_ms)
  printf '%s' "$PAYLOAD" | env -u CLAUDECODE CLAUDE_PLUGIN_OPTION_WIKI_ROOT="$W" bash "$HOOK" >/dev/null 2>"$TMP/err"
  t1=$(now_ms)
  echo $((t1 - t0))
}
stats() { sort -n | awk '{a[NR]=$1} END {printf "min %5d  median %5d  max %5d ms  (n=%d)\n", a[1], a[int((NR+1)/2)], a[NR], NR}'; }

echo "plugin $(git -C "$ROOT" rev-parse --short HEAD)  wiki $(cd "$W" && git ls-files '*.md' | wc -l | tr -d ' ') pages  edit page: $PAGE"
for c in clean edit; do
  run "$c" >/dev/null       # warm-up
  printf '%-6s ' "$c"; for _ in $(seq "$RUNS"); do run "$c"; done | stats
done
pushed=$(git -C "$TMP/origin.git" rev-list --count HEAD)
committed=$(git -C "$W" rev-list --count HEAD)
echo "commits in clone: $committed, on origin: $pushed (equal = every commit pushed)"
[ -s "$TMP/err" ] && { echo "last hook stderr:"; tail -5 "$TMP/err"; }
exit 0
