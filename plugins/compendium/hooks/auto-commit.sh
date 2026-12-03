#!/usr/bin/env bash
# Stop / SessionEnd hook: auto-commit the wiki so ending or force-terminating a session never
# loses agent-authored findings. The work is in auto-commit.py (one interpreter; its docstring
# is the contract); this launcher only finds Python and hands over, as cheaply as bash allows:
# no uname, no pipe, exec. On Windows the interpreter probe is cached per machine.
set -u
# Resolved before anything else: a relative ${BASH_SOURCE[0]} means nothing once the cwd moves.
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
py="${WIKI_PYTHON:-}"
if [ -z "$py" ]; then
  case "${OSTYPE:-}" in
    msys*|cygwin*|win32*)
      # python3 on Windows is often the Microsoft Store stub; wiki-python.sh knows how to pick.
      cache="${TMPDIR:-/tmp}/compendium-python.path"
      [ -r "$cache" ] && IFS= read -r py < "$cache"
      if [ -z "$py" ] || ! [ -x "$py" ]; then
        py=$("$H/wiki-python.sh" --which 2>/dev/null) || py=""
        [ -n "$py" ] && py=$(command -v "$py") && printf '%s\n' "$py" > "$cache" 2>/dev/null
      fi ;;
    *) py=python3 ;;
  esac
fi
# No Python: nothing to run. Session start reports the missing interpreter; a Stop hook that
# fails here would only show the author a broken session on every turn.
[ -n "$py" ] || exit 0
export WIKI_PYTHON="$py" PYTHONUTF8=1 PYTHONDONTWRITEBYTECODE=1 PYTHONIOENCODING=utf-8
exec "$py" "$H/auto-commit.py"
