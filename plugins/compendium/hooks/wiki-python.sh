#!/usr/bin/env bash
# Run Python 3 portably: python3 on macOS/Linux; on Windows Git Bash, python or py (python3 there
# is often the Microsoft Store stub). On Windows, CRLF from the interpreter is stripped so shell
# callers compare clean values; the interpreter's exit status is kept.
# Usage: wiki-python.sh <script.py|-c code> [args...]
set -u
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) win=1 ;;
  *) win=0 ;;
esac
py=""
if [ -n "${WIKI_PYTHON:-}" ]; then
  py="$WIKI_PYTHON"
elif [ "$win" = 0 ]; then
  py=python3
else
  for c in python py python3; do
    if command -v "$c" >/dev/null 2>&1 && "$c" -c 'import sys; sys.exit(sys.version_info < (3, 8))' >/dev/null 2>&1; then
      py="$c"; break
    fi
  done
fi
[ -n "$py" ] || { echo "wiki-python: no Python 3 found (install Python 3.8+)" >&2; exit 127; }
# --which: print the chosen interpreter. A script that calls the launcher many times resolves
# once and exports WIKI_PYTHON, so later calls skip the probe (one interpreter start each).
if [ "${1:-}" = "--which" ]; then printf '%s\n' "$py"; exit 0; fi
# UTF-8 for files, pipes and subprocess output whatever the host code page (cp1252 on Windows),
# and no __pycache__/ beside the hooks: inside a wiki it is an untracked dir dirtying the tree.
export PYTHONUTF8=1 PYTHONDONTWRITEBYTECODE=1
if [ "$win" = 0 ]; then
  exec "$py" "$@"
fi
export PYTHONIOENCODING=utf-8
"$py" "$@" | tr -d '\r'
exit "${PIPESTATUS[0]}"
