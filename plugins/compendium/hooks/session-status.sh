#!/usr/bin/env bash
# SessionStart hook: inject the wiki's current focus + health into the session context.
# Read-only and fast. Silent until the wiki is initialized (no nagging before wiki-setup runs):
# that check stays here, so a session in a project with no wiki never starts Python.
# The work happens in session-status.py (one interpreter for every helper; see its docstring).
set -uo pipefail
# On core.autocrlf hosts (Git for Windows' default) git prints "LF will be replaced by CRLF" on
# stderr for each touched file, and that noise reaches the agent as hook output. Silence the
# notice for this script's git calls; line-ending conversion itself is unchanged.
n="${GIT_CONFIG_COUNT:-0}"
export "GIT_CONFIG_KEY_$n=core.safecrlf" "GIT_CONFIG_VALUE_$n=false" GIT_CONFIG_COUNT=$((n + 1))

KB="${CLAUDE_PLUGIN_OPTION_WIKI_ROOT:-${WIKI_ROOT:-$HOME/wiki}}"
KB="${KB/#\~/$HOME}"

# Not initialized yet: nothing for the user (no nagging before wiki-setup runs), and one line
# for the agent, so a mistyped root or a pending setup is found when the user asks about the
# wiki instead of failing silently. No Python is started.
if [ ! -f "$KB/KNOWLEDGE.md" ]; then
  k=${KB//\\/\\\\}; k=${k//\"/\\\"}
  fix="echo '{\\\"WIKI_ROOT\\\":\\\"<path>\\\"}' | claude plugin configure compendium@compendium --values-stdin, then restart Claude Code"
  shopt -s nullglob dotglob; entries=("$KB"/*); shopt -u nullglob dotglob
  if [ "${#entries[@]}" -eq 0 ]; then
    # Missing or empty: setup has not run yet. Nothing for the user; one line for the agent.
    printf '{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "(compendium plugin: no wiki at %s yet. If the user asks about their wiki or notes, offer the wiki-setup skill. If their wiki is elsewhere, set the root: %s.)"}}\n' "$k" "$fix"
  else
    # Has files but is not a wiki: the root is wrong (a mistyped install answer), so every hook is
    # reading and saving nothing. That must reach the user, not only the agent.
    why="has files but is not a wiki"
    case "$(basename "$KB")" in .claude|.codex) why="is an agent's configuration folder, not a wiki" ;; esac
    [ -f "$KB/settings.json" ] && why="is an agent's configuration folder, not a wiki"
    printf '{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "(compendium plugin: the configured wiki root %s %s, so nothing is read or saved there. Help the user fix it: if their wiki is elsewhere, %s; to create one, the wiki-setup skill.)"}, "systemMessage": "compendium: the wiki root is set to %s, which %s. Nothing is being read or saved there. If your wiki is somewhere else, change the root (/plugin configure compendium); to create a wiki, ask me to set up the wiki."}\n' "$k" "$why" "$fix" "$k" "$why"
  fi
  exit 0
fi

H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$H/wiki-python.sh"

# The payload, read with a bound: a hook runner that leaves stdin open must not hang the start.
hook_input=""
if [ ! -t 0 ]; then
  IFS= read -r -d '' -t 2 hook_input || true
fi
out=""
if [ -x "$PY" ] && [ -f "$H/session-status.py" ]; then
  out=$(printf '%s' "$hook_input" | WIKI_BASH="$BASH" "$PY" "$H/session-status.py" "$KB" "$H" 2>/dev/null)
fi
if [ -n "$out" ]; then
  printf '%s\n' "$out"
else
  # No Python 3 (or it died before reporting): still name the root and say why the rest is missing.
  k=${KB//\\/\\\\}; k=${k//\"/\\\"}
  printf '{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "(wiki root: %s)\\n\\n"}, "systemMessage": "wiki: session status unavailable -- Python 3 not found or failed (run: bash %s/session-status.sh)"}\n' "$k" "$H"
fi
exit 0
