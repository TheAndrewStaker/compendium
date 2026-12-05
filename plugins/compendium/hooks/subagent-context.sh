#!/usr/bin/env bash
# SubagentStart hook: hand a new subagent the context enabled extensions give it (phase
# subagent-context in hooks/ext.py). Silent when the wiki is not set up or nothing is enabled.
set -u
KB="${CLAUDE_PLUGIN_OPTION_WIKI_ROOT:-${WIKI_ROOT:-$HOME/wiki}}"
KB="${KB/#\~/$HOME}"
[ -f "$KB/KNOWLEDGE.md" ] && [ -f "$KB/wiki.config.json" ] || exit 0
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$H/wiki-python.sh" "$H/subagent-context.py" "$KB"
