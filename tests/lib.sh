# Shared test helpers. Every file in tests/sections/ sources this first; tests/run.sh runs the
# sections (in parallel by default). Sourcing it gives a section:
#   ROOT (repo), CORE (plugins/compendium), H (core hooks dir), WT (plugins/compendium-worktrack),
#   X (the worktrack extension payload, $WT/ext/worktrack), wt_enable, Q (wiki-query command), CR
#   (a literal carriage return), pathdir, assert / assert_contains / finish, and a fresh commit-1
#   fixture wiki in $W, exported as WIKI_ROOT.
# A section must create every other piece of state it uses: sections never share state.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE="$ROOT/plugins/compendium"
H="$CORE/hooks"
WT="$ROOT/plugins/compendium-worktrack"
X="$WT/ext/worktrack"
# Payload scripts run straight from $X find core's wikilib here (the runner sets it in a wiki).
export WIKI_CORE_LIB="$H"

# wt_enable <wiki>: turn work tracking on the way setup does, minus the template edits, so a
# fixture keeps the exact AGENTS.md/STATE.md it wrote: copy the payload to .wiki/ext/worktrack/,
# list "worktrack" under "extensions", add initiatives/ and open-asks/ to content_dirs and
# prose_dirs (from core's defaults when the config does not set them). Run it after the fixture
# writes its wiki.config.json. The real setup is tested on its own (tests/sections/36-*).
wt_enable() {
  mkdir -p "$1/.wiki/ext/worktrack"
  cp "$X"/*.py "$X"/*.sh "$X"/ext.json "$1/.wiki/ext/worktrack/"
  python3 - "$1" "$H" <<'PY'
import json, os, sys
kb, hooks = sys.argv[1], sys.argv[2]
sys.path.insert(0, hooks)
import wikilib
p = os.path.join(kb, "wiki.config.json")
try:
    cfg = json.load(open(p, encoding="utf-8"))
except FileNotFoundError:
    cfg = {}
eff = wikilib.load_config(kb)
ext = cfg.get("extensions") or []
if "worktrack" not in ext:
    ext.append("worktrack")
cfg["extensions"] = ext
for key in ("content_dirs", "prose_dirs"):
    cur = list(cfg.get(key) or eff[key])
    for d in ("initiatives/", "open-asks/"):
        if d not in cur:
            cur.append(d)
    cfg[key] = cur
with open(p, "w", encoding="utf-8", newline="\n") as fh:
    json.dump(cfg, fh, indent=2)
PY
}
# Invoke the interpreter explicitly: the `#!/usr/bin/env python3` shebang is not exec-able on
# every host (some Python launchers cannot be run through MSYS `env`), so never rely on it.
Q="python3 $CORE/bin/wiki-query"
# Git Bash: mktemp's /tmp/... is an MSYS path that native Windows Python cannot open once it
# travels inside a string (python -c code, a JSON payload, a config file), and Python prints the
# C:/... form back. Make temp paths the mixed C:/... form, which bash and Python both read.
if command -v cygpath >/dev/null 2>&1; then
  TMPDIR="$(cygpath -m "${TMPDIR:-/tmp}")"; export TMPDIR
fi
# A directory for PATH: the C:/... form's colon would split it, so use the /c/... form there.
pathdir() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s' "$1"; fi; }
# exe_stub <file>: make a Python stub command (a script written to <file>, e.g. $T/bin/gh) runnable
# by a product that starts it with subprocess.run(["gh", ...]). POSIX runs the script by its
# shebang. Windows CreateProcess runs only .exe files, so build <file>.exe beside it the way pip
# builds console scripts: distlib's launcher, a shebang naming this Python, then the script
# zipped as __main__.py. Fails loudly when pip's launcher is missing.
exe_stub() {
  chmod +x "$1"
  command -v cygpath >/dev/null 2>&1 || return 0
  python3 - "$(cygpath -m "$1")" <<'PY' || { echo "exe_stub: cannot build $1.exe" >&2; return 1; }
import io, os, platform, sys, zipfile
import pip._vendor.distlib as d
src = sys.argv[1]
arm = platform.machine().lower().startswith(("arm", "aarch"))
with open(os.path.join(os.path.dirname(d.__file__), "t64-arm.exe" if arm else "t64.exe"), "rb") as fh:
    launcher = fh.read()
buf = io.BytesIO()
with zipfile.ZipFile(buf, "w") as z, open(src, encoding="utf-8") as fh:
    z.writestr("__main__.py", fh.read())
with open(src + ".exe", "wb") as fh:
    fh.write(launcher + ('#!"%s"\n' % sys.executable).encode("utf-8") + buf.getvalue())
PY
}
# A literal CR for patterns: Git Bash's bash drops $'\r' inside a $(...) body.
CR="$(printf '\r')"

pass=0; fail=0
assert() { # assert "<label>" <expected> <actual>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'PASS  %s\n' "$1"
  else fail=$((fail+1)); printf 'FAIL  %s (expected %s, got %s)\n' "$1" "$2" "$3"; fi
}
assert_contains() { # assert_contains "<label>" "<needle>" "<haystack>"
  if printf '%s' "$3" | grep -qF -- "$2"; then pass=$((pass+1)); printf 'PASS  %s\n' "$1"
  else fail=$((fail+1)); printf 'FAIL  %s (missing: %s)\n' "$1" "$2"; fi
}
# finish: the last line of every section. tests/run.sh reads this machine line; a section that
# dies before reaching it is reported as crashed, never as green.
finish() {
  rm -rf "$(dirname "$W")"
  printf 'SECTION-RESULT pass=%d fail=%d\n' "$pass" "$fail"
  [ "$fail" -eq 0 ]
}

# ---- the shared fixture wiki (commit 1: clean, one orphan, one missed link) ----
W="$(mktemp -d)/wiki"
mkdir -p "$W"/{entities,concepts,notes,analyses,sources}
export WIKI_ROOT="$W"
# The harness option wins over WIKI_ROOT in the hooks: inherited from a live session, it would
# point auto-commit at the user's real wiki.
unset CLAUDE_PLUGIN_OPTION_WIKI_ROOT
cat > "$W/KNOWLEDGE.md" <<'EOF'
---
type: index
title: Fixture index
---
Map. [entities/index.md](entities/index.md) · [concepts/index.md](concepts/index.md)
EOF
cat > "$W/STATE.md" <<'EOF'
---
type: state
title: State
---
## Focus
- fixture
EOF
cat > "$W/entities/index.md" <<'EOF'
---
type: index
title: Entities
---
- [Alpha System](alpha.md)
EOF
cat > "$W/concepts/index.md" <<'EOF'
---
type: index
title: Concepts
---
- [Beta Concept](beta.md)
EOF
cat > "$W/entities/alpha.md" <<'EOF'
---
type: entity
title: Alpha System
timestamp: 2026-01-01
---
Alpha builds on the [Beta Concept](../concepts/beta.md).
EOF
cat > "$W/concepts/beta.md" <<'EOF'
---
type: concept
title: Beta Concept
timestamp: 2026-01-01
synthesized_from: ../sources/beta-src.md
---
A concept used by [Alpha System](../entities/alpha.md).
EOF
# orphan (no inbound link) that MENTIONS "Beta Concept" in prose without linking it -> missed-link
cat > "$W/notes/orphan.md" <<'EOF'
---
type: notes
title: Orphan note
---
This note discusses the Beta Concept at length but never links it.
EOF
echo "original source text" > "$W/sources/beta-src.md"

git -C "$W" init -q
git -C "$W" add -A
git -C "$W" -c user.name=t -c user.email=t@t commit -qm c1

# w_at_c3: bring $W to the state the single-file suite reached at its commit c3 (the source
# changed in c2; beta.md renamed to beta-renamed.md with every link repointed in c3). Sections
# that ran after that point against the shared wiki call this instead of depending on the
# section that produced it.
w_at_c3() {
  echo "the source text CHANGED substantively" > "$W/sources/beta-src.md"
  git -C "$W" add -A
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm c2
  git -C "$W" mv concepts/beta.md concepts/beta-renamed.md
  python3 "$H/rewrite-links.py" concepts/beta.md concepts/beta-renamed.md "$W" --apply >/dev/null
  git -C "$W" add -A >/dev/null 2>&1
  git -C "$W" -c user.name=t -c user.email=t@t commit -qm c3
}
