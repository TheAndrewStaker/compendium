#!/usr/bin/env bash
# Deterministic knowledge-base lint. Pre-commit-gated + run on demand: bash hooks/lint.sh [WIKI_ROOT]
# The work happens in lint.py, which runs every checker in one interpreter (see its docstring for
# the gates, the advisories, WIKI_LINT_GATE_ONLY and the exit codes). This wrapper stays so the
# entry point every hook, skill and wiki already calls keeps working.
set -uo pipefail
# On core.autocrlf hosts (Git for Windows' default) git prints "LF will be replaced by CRLF" on
# stderr for each touched file, and that noise reaches the agent as hook output. Silence the
# notice for this script's git calls; line-ending conversion itself is unchanged.
n="${GIT_CONFIG_COUNT:-0}"
export "GIT_CONFIG_KEY_$n=core.safecrlf" "GIT_CONFIG_VALUE_$n=false" GIT_CONFIG_COUNT=$((n + 1))
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$H/wiki-python.sh"
# Probe for the interpreter once; every child script reuses it.
[ -n "${WIKI_PYTHON:-}" ] || { WIKI_PYTHON=$("$PY" --which 2>/dev/null) && export WIKI_PYTHON; }
if ! [ -x "$PY" ]; then echo "lint: Python 3 required" >&2; exit 2; fi
if [ ! -f "$H/lint.py" ]; then
  echo "FAIL (lint.py missing from $H)" >&2
  echo "refresh the vendored engine: bin/wiki-vendor --install \"${1:-<wiki root>}\"" >&2
  exit 2
fi
KB="${1:-${CLAUDE_PLUGIN_OPTION_WIKI_ROOT:-${WIKI_ROOT:-$HOME/wiki}}}"
KB="${KB/#\~/$HOME}"
exec "$PY" "$H/lint.py" "$KB"
