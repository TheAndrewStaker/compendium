#!/usr/bin/env bash
# SessionStart hook: inject the wiki's current focus + health into the session context.
# Read-only and fast. Silent until the wiki is initialized (no nagging before wiki-setup runs).
#   - pulls (rebase, autostash) if an upstream is configured, bounded so a stalled remote
#     can't hang session start, so a second machine starts current
#   - surfaces wiki-health problems (failed auto-commit/push, missing lint gate)
#   - young-wiki hint (capture, don't query)
#   - enabled extensions' session-context phase (hooks/ext.py), e.g. a work board
#   - sources org/personal drop-ins from $KB/status.d/*.sh
set -uo pipefail
# On core.autocrlf hosts (Git for Windows' default) git prints "LF will be replaced by CRLF" on
# stderr for each touched file, and that noise reaches the agent as hook output. Silence the
# notice for this script's git calls; line-ending conversion itself is unchanged.
n="${GIT_CONFIG_COUNT:-0}"
export "GIT_CONFIG_KEY_$n=core.safecrlf" "GIT_CONFIG_VALUE_$n=false" GIT_CONFIG_COUNT=$((n + 1))
PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wiki-python.sh"
# Probe for the interpreter once; every later launcher call (and child script) reuses it.
[ -n "${WIKI_PYTHON:-}" ] || { WIKI_PYTHON=$("$PY" --which 2>/dev/null) && export WIKI_PYTHON; }

KB="${CLAUDE_PLUGIN_OPTION_WIKI_ROOT:-${WIKI_ROOT:-$HOME/wiki}}"
KB="${KB/#\~/$HOME}"

# Not initialized yet -> stay completely silent (adopters haven't run wiki-setup).
[ -f "$KB/KNOWLEDGE.md" ] || exit 0

# The resolved root, stated once: add-on skills cannot read this plugin's WIKI_ROOT option, so
# they take the path from here.
ctx="(wiki root: $KB)"$'\n\n'
warn=""
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

hook_input=""
if [ ! -t 0 ]; then
  IFS= read -r -d '' -t 2 hook_input || true
fi

# 0. Sync down first, BOUNDED: never let a stalled remote block session start. Only
#    attempted when origin + an upstream are configured. macOS ships no GNU `timeout`, so
#    this backgrounds the pull and polls briefly instead: past PULL_TIMEOUT seconds it
#    terminates the attempt so it cannot mutate the checkout after session context was
#    captured. Override the wait via $WIKI_PULL_TIMEOUT (tests only).
if git -C "$KB" remote get-url origin >/dev/null 2>&1 \
   && git -C "$KB" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
  PULL_TIMEOUT="${WIKI_PULL_TIMEOUT:-5}"
  git -C "$KB" pull --rebase --autostash -q >/dev/null 2>&1 &
  pull_pid=$!
  waited=0
  while [ "$waited" -lt "$PULL_TIMEOUT" ] && kill -0 "$pull_pid" 2>/dev/null; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$pull_pid" 2>/dev/null; then
    kill "$pull_pid" 2>/dev/null || true
    wait "$pull_pid" 2>/dev/null || true
    warn="wiki pull --rebase exceeded ${PULL_TIMEOUT}s (slow/stalled remote) -- terminated; retry manually"
  else
    wait "$pull_pid"
    pull_rc=$?
    [ "$pull_rc" -ne 0 ] && warn="wiki pull --rebase failed (diverged?) -- resolve in $KB before it drifts"
  fi
fi

# 1. Health: a failed auto-commit/push or a missing lint gate must not stay silent.
if [ -f "$KB/.auto-commit-failed" ]; then
  warn="${warn:+$warn | }wiki auto-commit is FAILING (see $KB/.auto-commit-failed); the agent has the details and should fix it"
  ctx+="Wiki changes are NOT being committed: they fail the wiki's commit gate. Fix these first (or tell the user what is needed), then the next turn commits them:"$'\n'"$(sed 's/^/  /' "$KB/.auto-commit-failed")"$'\n\n'
fi
# An extension step that commits on its own (stop-pre-commit) and failed leaves its stderr here.
for xerr in "$(git -C "$KB" rev-parse --absolute-git-dir 2>/dev/null)"/compendium/ext-*.err; do
  [ -s "$xerr" ] || continue
  xname=$(basename "$xerr" .err); xname=${xname#ext-}
  warn="${warn:+$warn | }extension $xname: a step at Stop is FAILING (see $xerr) -- its commit was refused and rolled back"
done
[ -f "$KB/.push-failed" ] && warn="${warn:+$warn | }wiki push is FAILING (see $KB/.push-failed) -- commits are local-only"
# Vendored engine against the plugin: a plugin change this wiki lacks, or a local edit not yet upstream.
if [ -f "$KB/hooks/VENDOR.manifest" ] && [ -x "$PY" ]; then
  vsum=$(CLAUDE_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}" \
    "$PY" "$(dirname "${BASH_SOURCE[0]}")/vendor-check.py" "$KB" 2>/dev/null)
  vb=$(printf '%s\n' "$vsum" | grep -c '^  VENDOR-BEHIND')
  va=$(printf '%s\n' "$vsum" | grep -c '^  VENDOR-AHEAD')
  [ "$vb" -gt 0 ] && warn="${warn:+$warn | }wiki engine is $vb file(s) behind the plugin -- refresh: $(printf '%s\n' "$vsum" | sed -n 's/^  refresh: //p')"
  [ "$va" -gt 0 ] && warn="${warn:+$warn | }wiki engine has $va local edit(s) not in the plugin -- upstream them: $(printf '%s\n' "$vsum" | sed -n 's/^  VENDOR-AHEAD \([^ ]*\).*/\1/p' | tr '\n' ' ')"
fi
if [ "$(git -C "$KB" config core.hooksPath 2>/dev/null)" != "hooks" ]; then
  warn="${warn:+$warn | }wiki lint gate not installed -- run: git -C $KB config core.hooksPath hooks"
fi
# Contract check: a wiki no user instruction file points at is inert (no session knows to consult it).
# Warn if the always-loaded user CLAUDE.md doesn't reference the wiki (its root path, KNOWLEDGE.md,
# AGENTS.md import, or wiki-query). This is the guard behind wiki-setup's offered contract wiring.
CLAUDE_MD="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md"
if [ -f "$CLAUDE_MD" ] && ! grep -qiF -e "KNOWLEDGE.md" -e "wiki-query" -e "$KB" "$CLAUDE_MD" 2>/dev/null; then
  warn="${warn:+$warn | }wiki exists but $CLAUDE_MD doesn't point at it -- run the wiki-setup skill to wire the AGENTS.md contract, or sessions won't consult the wiki"
fi

# 1b. Maintenance nudges: an unrun-mechanism detector. Disabled unless wiki.config.json sets
# reflect_nudge_days > 0. Two independent one-line signals, both best-effort (never block).
if [ -x "$PY" ]; then
  nudge_days=$("$PY" - "$H" "$KB" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import wikilib
print(wikilib.load_config(sys.argv[2]).get("reflect_nudge_days", 0))
PY
)
  case "${nudge_days:-0}" in
    ''|*[!0-9]*)
      warn="${warn:+$warn | }maintenance: reflect_nudge_days is not a whole number ('${nudge_days}'), ignoring"
      nudge_days=0 ;;
  esac
  if [ "$nudge_days" -gt 0 ]; then
    newest_reflect=$(ls "$KB"/analyses/reflection-*.md 2>/dev/null | sort | tail -1)
    if [ -z "$newest_reflect" ]; then
      warn="${warn:+$warn | }maintenance: reflect has never run (cap ${nudge_days}d)"
    else
      rdate=$(basename "$newest_reflect" | sed -n 's/^reflection-\([0-9-]*\)\.md$/\1/p')
      rage=$("$PY" -c "import datetime,sys
try:
    d=datetime.date.fromisoformat(sys.argv[1])
except ValueError:
    sys.exit(1)
print((datetime.date.today()-d).days)" "$rdate" 2>/dev/null)
      if [ -n "${rage:-}" ] && [ "$rage" -gt "$nudge_days" ]; then
        warn="${warn:+$warn | }maintenance: reflect last ran ${rage}d ago (cap ${nudge_days}d)"
      fi
    fi
  fi
fi

# 1b1. Source re-checks: pages citing a source that changed after the page was last verified.
# Cursor-free (stale-source.py --due), so a flag clears only when the page records reviewed:.
if [ -f "$H/stale-source.py" ] && [ -x "$PY" ] \
   && git -C "$KB" rev-parse --git-dir >/dev/null 2>&1; then
  due_out=$("$PY" "$H/stale-source.py" --due "$KB" 2>/dev/null || true)
  due_pages=$(printf '%s\n' "$due_out" | sed -n 's/^  RE-CHECK \([^ ]*\) .*/\1/p' | sort -u)
  due_n=$(printf '%s\n' "$due_pages" | grep -c . || true)
  if [ "${due_n:-0}" -gt 0 ]; then
    due_eg=$(printf '%s\n' "$due_pages" | head -3 | paste -sd ',' - | sed 's/,/, /g')
    warn="${warn:+$warn | }sources: ${due_n} page(s) cite a source changed since they were verified (${due_eg}); reflect re-checks them"
  fi
fi

# 1c. Lint-history delta: a one-line summary of which advisory counters changed between the
# last two lint runs (disabled implicitly when fewer than 2 history lines exist).
hist=$(git -C "$KB" rev-parse --absolute-git-dir 2>/dev/null || true)
hist="${hist:+$hist/compendium/lint-history.tsv}"
[ -n "$hist" ] && [ -f "$hist" ] || hist="$KB/.compendium/lint-history.tsv"
if [ -f "$hist" ]; then
  delta=$("$PY" - "$hist" <<'PY'
import re, sys

path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as fh:
        lines = [l.rstrip("\n") for l in fh if l.strip()]
except OSError:
    lines = []
if len(lines) < 2:
    sys.exit(0)


def parse(line):
    parts = line.split("\t", 1)
    if len(parts) != 2:
        return {}
    return dict(re.findall(r"([\w-]+):(\?|\d+)", parts[1]))


prev, cur = parse(lines[-2]), parse(lines[-1])
changed = []
for key, cval in cur.items():
    pval = prev.get(key)
    if pval is None or pval == cval:
        continue
    note = " (checker failed)" if cval == "?" else ""
    changed.append(f"{key} {pval}->{cval}{note}")
if changed:
    print("advisories since last lint: " + ", ".join(changed))
PY
)
  [ -n "$delta" ] && warn="${warn:+$warn | }$delta"
fi

# 2. Extensions' session context (hooks/ext.py, phase session-context), e.g. a work board.
# They read what is on disk; pre-commit regenerates generated files, so session start stays
# read-only. They get the session's repo name (the main repository's name even inside a
# linked worktree: the common git dir's parent) and the hook payload.
if [ -f "$H/ext.py" ] && [ -x "$PY" ]; then
  common="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  repo_name=""
  if [ -n "$common" ]; then
    case "$common" in /*|?:/*) ;; *) common="$PWD/$common" ;; esac
    repo_name="$(basename "$(cd "$common/.." 2>/dev/null && pwd -P)")"
  fi
  ext_json=$(printf '%s' "$hook_input" | "$PY" "$H/ext.py" run session-context "$KB" --repo "$repo_name" 2>/dev/null || true)
  if [ -n "$ext_json" ]; then
    ext_ctx=$(printf '%s' "$ext_json" | "$PY" -c 'import json,sys
try: print(json.load(sys.stdin).get("context") or "", end="")
except Exception: pass')
    ext_warn=$(printf '%s' "$ext_json" | "$PY" -c 'import json,sys
try: print(json.load(sys.stdin).get("warn") or "", end="")
except Exception: pass')
    [ -n "$ext_ctx" ] && ctx+="${ext_ctx}"$'\n\n'
    [ -n "$ext_warn" ] && warn="${warn:+$warn | }${ext_warn}"
  fi
fi

# 3. Young-wiki hint: below the configured threshold, bias toward capture over query.
#    content_dirs + young_wiki_pages come from wiki.config.json (via wikilib defaults), not hardcoded.
if [ -x "$PY" ]; then
  read -r threshold globs < <("$PY" - "$H" "$KB" <<'PY'
import sys, os
sys.path.insert(0, sys.argv[1])
import wikilib
cfg = wikilib.load_config(sys.argv[2])
print(cfg["young_wiki_pages"], " ".join(d.rstrip("/") + "/*.md" for d in cfg["content_dirs"]))
PY
)
  if [ -n "${globs:-}" ]; then
    pages=$(git -C "$KB" ls-files ${globs} 2>/dev/null | wc -l | tr -d ' ')
    if [ -n "${threshold:-}" ] && [ "${pages:-0}" -lt "$threshold" ]; then
      ctx+="(Wiki is young (${pages:-0} content pages): capture findings as pages; don't expect query to retrieve much yet.)"$'\n\n'
    fi
  fi
fi

# 3b. Chat-only capture: after a compaction or a /clear, what the user asked for in the earlier
#     context survives only in its transcript. Point the agent at it once, at the loss point.
if [ -n "$hook_input" ] && [ -x "$PY" ]; then
  capture=$(printf '%s' "$hook_input" | "$PY" -c '
import glob, json, os, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
src, tp = d.get("source"), d.get("transcript_path") or ""
if src not in ("compact", "clear") or not tp:
    sys.exit(0)
def ran_clear(f):
    try:
        with open(f, "rb") as fh:
            fh.seek(0, 2)
            start = max(0, fh.tell() - 65536)
            fh.seek(start)
            tail = fh.read().decode("utf-8", "ignore").splitlines()[1 if start else 0:]
    except OSError:
        return False
    for line in reversed(tail):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if e.get("type") != "user":
            continue
        c = (e.get("message") or {}).get("content")
        return isinstance(c, str) and "<command-name>/clear</command-name>" in c
    return False

prev = tp
if src == "clear":
    d = os.path.dirname(tp)
    # Keep the separator the payload used: on Windows, os.path.join would print C:/x\\old.jsonl.
    sib = (lambda f: d + tp[len(d)] + os.path.basename(f)) if d else (lambda f: f)
    others = sorted((sib(f) for f in glob.glob(os.path.join(d, "*.jsonl"))
                     if os.path.abspath(f) != os.path.abspath(tp)), key=os.path.getmtime, reverse=True)
    prev = next((f for f in others[:20] if ran_clear(f)), "")
if prev and os.path.isfile(prev):
    print(prev)
' 2>/dev/null)
  if [ -n "$capture" ]; then
    ctx+="(Context was just compacted or cleared. Before other work, list the user's own turns with \`bash \"$PY\" \"$H/user-turns.py\" \"${capture}\"\` and file anything they asked for, committed to, or said they want to do that is not yet in the wiki, where this wiki's conventions say it belongs. Skip what is already filed; file nothing that is only chatter.)"$'\n\n'
  fi
fi

# 4. Org/personal drop-ins (e.g. an assignment injector). Each prints raw context to stdout.
if [ -d "$KB/status.d" ]; then
  for s in "$KB"/status.d/*.sh; do
    [ -f "$s" ] || continue
    out=$(WIKI_ROOT="$KB" bash "$s" 2>/dev/null || true)
    [ -n "$out" ] && ctx+="$out"$'\n\n'
  done
fi


if command -v jq >/dev/null 2>&1; then
  jq -n --arg c "$ctx" --arg w "$warn" '
    (if $c != "" then {hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $c}} else {} end)
    + (if $w != "" then {systemMessage: ("wiki: " + $w)} else {} end)'
else
  # jq absent: still surface context on stdout (SessionStart treats stdout as context).
  [ -n "$ctx" ] && printf '%s\n' "$ctx"
  [ -n "$warn" ] && printf 'wiki: %s\n' "$warn" >&2
fi
exit 0
