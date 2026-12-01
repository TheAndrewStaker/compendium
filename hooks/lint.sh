#!/usr/bin/env bash
# Deterministic knowledge-base lint (fast, single-pass Python). Pre-commit-gated + run on demand.
# Hard-fails on broken links or unresolved commit-gate tokens; orphans / islands / missed-links /
# no-type / stale / collisions / unindexed / inbox soft-cap / timestamp-drift / rubber-stamp /
# external / ignored-targets are advisory.
# "external" is advisory by necessity: those targets live outside the wiki root, so gating them
# would hand the verdict to an unrelated repo's working tree. "ignored-targets" names the
# inverse blind spot: a target the working tree has and git is set to ignore, so it is present
# for the author and gone in every clone. Both can be gated per wiki via advisory_budgets.
# Source-freshness (stale-source.py) is a separate triggered tool, surfaced at session start.
set -uo pipefail
PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wiki-python.sh"

KB="${1:-${CLAUDE_PLUGIN_OPTION_WIKI_ROOT:-${WIKI_ROOT:-$HOME/wiki}}}"
KB="${KB/#\~/$HOME}"
H="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ ! -d "$KB" ]; then echo "lint: wiki root not found: $KB" >&2; exit 2; fi
if ! [ -x "$PY" ]; then echo "lint: Python 3 required" >&2; exit 2; fi

if [ -t 1 ]; then C=$'\033[36m'; R=$'\033[31m'; G=$'\033[32m'; Z=$'\033[0m'; else C=""; R=""; G=""; Z=""; fi

# lint-core is the GATE (broken links + unresolved tokens). If it crashes we cannot trust the
# counts, so FAIL CLOSED (show the error, exit 2) instead of silently passing. graph/missed are
# advisory: a crash there warns but never blocks.
# An ABSENT checker is not an advisory that happened to print nothing: its counter would
# read "?" and the run would look complete. A partial vendored copy did exactly that.
missing_checkers=""
for c in lint-core.py graph-check.py missed-links.py wanted-pages.py inbox-check.py \
         timestamp-drift.py rubber-stamp.py frontmatter-portability.py neighbor-scope.py \
         vendor-check.py initiative-check.py vocab-check.py; do
  [ -f "$H/$c" ] || missing_checkers="${missing_checkers:+$missing_checkers }$c"
done
if [ -n "$missing_checkers" ]; then
  echo "lint: error: ${R}FAIL${Z} (checkers missing from $H: $missing_checkers)" >&2
  echo "refresh the vendored engine: bin/wiki-vendor --install \"$KB\"" >&2
  exit 2
fi

# WIKI_LINT_GATE_ONLY=1 runs only what can fail the commit: the hard checks, plus an advisory
# checker whose counter advisory_budgets gates. It prints failures only and writes no history.
gate_only=${WIKI_LINT_GATE_ONLY:-0}
budgeted=$("$PY" - "$KB" <<'PY' 2>/dev/null || true
import json, os, sys
try:
    cfg = json.load(open(os.path.join(sys.argv[1], "wiki.config.json"), encoding="utf-8"))
except (FileNotFoundError, ValueError, OSError):
    cfg = {}
b = cfg.get("advisory_budgets", {})
print(" ".join(k for k, v in b.items() if isinstance(v, int) and v >= 0))
PY
)
needed() { # needed <budget-name>: run an advisory checker in gate-only mode only if budgeted
  [ "$gate_only" != "1" ] || case " $budgeted " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

core_err=$(mktemp)
core=$("$PY" "$H/lint-core.py" "$KB" 2>"$core_err")
core_rc=$?
graph=""; missed=""; wanted=""; inbox=""; drift=""; rubber=""; neigh=""; vendor=""; vocab=""
needed islands && graph=$("$PY" "$H/graph-check.py" "$KB" 2>/dev/null || true)
needed missed_links && missed=$("$PY" "$H/missed-links.py" "$KB" 2>/dev/null || true)
mla_out=""
needed missed_links_added && mla_out=$("$PY" "$H/missed-links.py" --delta "$KB" 2>/dev/null || true)
needed rubber_stamp && rubber=$("$PY" "$H/rubber-stamp.py" "$KB" 2>/dev/null || true)
if [ "$gate_only" != "1" ]; then
  wanted=$("$PY" "$H/wanted-pages.py" "$KB" 2>/dev/null || true)
  inbox=$("$PY" "$H/inbox-check.py" "$KB" 2>/dev/null || true)
  drift=$("$PY" "$H/timestamp-drift.py" "$KB" 2>/dev/null || true)
  neigh=$("$PY" "$H/neighbor-scope.py" "$KB" 2>/dev/null || true)
  vendor=$("$PY" "$H/vendor-check.py" "$KB" 2>/dev/null || true)
fi
port=$("$PY" "$H/frontmatter-portability.py" "$KB" 2>/dev/null || true)
{ needed unknown_type || needed uncheckable_sources_added; } \
  && vocab=$("$PY" "$H/vocab-check.py" "$KB" 2>/dev/null || true)
init=$("$PY" "$H/initiative-check.py" "$KB" 2>/dev/null || true)

if [ "$gate_only" = "1" ]; then
  # Only the lines that can fail the commit, so a blocked commit names its cause.
  printf '%s\n' "$core" "$port" "$init" \
    | grep -E '^  (BROKEN|UNRESOLVED|BADYAML|INIT-FAIL|PORT-DUPKEY|PORT-TAB|PORT-HASH) ' || true
  exec 3>&1 1>/dev/null
fi
echo "${C}== knowledge-base lint ==${Z}"
if [ "$core_rc" -ne 0 ]; then
  echo "lint: error: ${R}FAIL${Z} (lint-core crashed; failing closed rather than passing blind):" >&2
  cat "$core_err" >&2
  rm -f "$core_err"; exit 2
fi
rm -f "$core_err"
printf '%s\n' "$core"   | grep -vE '^CORE ' || true
printf '%s\n' "$graph"  | grep '^  ISLAND' || true
printf '%s\n' "$missed" | grep '^  MISSED-LINK' || true
printf '%s\n' "$mla_out" | grep '^  MISSED-LINK-ADDED' || true
printf '%s\n' "$wanted" | grep '^  WANTED' || true
printf '%s\n' "$inbox"  | grep '^  INBOX-' || true
printf '%s\n' "$drift"  | grep '^  DRIFT' || true
printf '%s\n' "$rubber" | grep '^  RUBBER-STAMP' || true
printf '%s\n' "$port"   | grep '^  PORT-' || true
printf '%s\n' "$vocab"  | grep -E '^  (UNKNOWN-TYPE|UNCHECKABLE-ADDED) ' || true
printf '%s\n' "$neigh"  | grep '^  NEIGHBOR' || true
printf '%s\n' "$vendor" | grep '^  VENDOR-' || true
printf '%s\n' "$init"   | grep '^  INIT-FAIL' || true

b=$(printf '%s\n'  "$core"   | sed -n 's/^CORE broken=\([0-9]*\).*/\1/p')
u=$(printf '%s\n'  "$core"   | sed -n 's/^CORE [^ ]* unresolved=\([0-9]*\).*/\1/p')
by=$(printf '%s\n' "$core"   | sed -n 's/.* badyaml=\([0-9]*\).*/\1/p')
nt=$(printf '%s\n' "$core"   | sed -n 's/.* notype=\([0-9]*\).*/\1/p')
st=$(printf '%s\n' "$core"   | sed -n 's/.* stale=\([0-9]*\).*/\1/p')
orp=$(printf '%s\n' "$core"  | sed -n 's/.* orphan=\([0-9]*\).*/\1/p')
col=$(printf '%s\n' "$core"  | sed -n 's/.* collision=\([0-9]*\).*/\1/p')
unx=$(printf '%s\n' "$core"  | sed -n 's/.* unindexed=\([0-9]*\).*/\1/p')
mf=$(printf '%s\n' "$core"   | sed -n 's/.* missingfield=\([0-9]*\).*/\1/p')
de=$(printf '%s\n' "$core"   | sed -n 's/.* deadend=\([0-9]*\).*/\1/p')
sp=$(printf '%s\n' "$core"   | sed -n 's/.* staleptr=\([0-9]*\).*/\1/p')
ch=$(printf '%s\n' "$core"   | sed -n 's/.* chain=\([0-9]*\).*/\1/p')
ex=$(printf '%s\n' "$core"   | sed -n 's/.* external=\([0-9]*\).*/\1/p')
em=$(printf '%s\n' "$core"   | sed -n 's/.* extmissing=\([0-9]*\).*/\1/p')
ig=$(printf '%s\n' "$core"   | sed -n 's/.* ignored=\([0-9]*\)$/\1/p')
islands=$(printf '%s\n' "$graph"  | sed -n 's/^COMPONENTS=[0-9]* ISLAND_NODES=//p')
ml=$(printf '%s\n' "$missed" | sed -n 's/^MISSED_LINKS=//p')
mla=$(printf '%s\n' "$mla_out" | sed -n 's/^MISSED_LINKS_ADDED=//p')
wp=$(printf '%s\n' "$wanted" | sed -n 's/^WANTED=\([0-9]*\).*/\1/p')
ib=$(printf '%s\n' "$inbox"  | sed -n 's/^INBOX=//p')
dr=$(printf '%s\n' "$drift"  | sed -n 's/^DRIFT=\([0-9]*\).*/\1/p')
rs=$(printf '%s\n' "$rubber" | sed -n 's/^RUBBER-STAMP=\([0-9]*\).*/\1/p')
vn=$(printf '%s\n' "$vendor" | sed -n 's/^VENDOR=//p')
dk=$(printf '%s\n' "$port"   | sed -n 's/^PORT dupkey=\([0-9]*\).*/\1/p')
tb=$(printf '%s\n' "$port"   | sed -n 's/^PORT [^ ]* tab=\([0-9]*\).*/\1/p')
hc=$(printf '%s\n' "$port"   | sed -n 's/.* hash=\([0-9]*\).*/\1/p')
pa=$(printf '%s\n' "$port"   | sed -n 's/.* ambig=\([0-9]*\).*/\1/p')
pd=$(printf '%s\n' "$port"   | sed -n 's/.* desc=\([0-9]*\).*/\1/p')
os=$(printf '%s\n' "$port"   | sed -n 's/.* status=\([0-9]*\).*/\1/p')
ut=$(printf '%s\n' "$vocab"  | sed -n 's/^VOCAB unknown_type=\([0-9]*\).*/\1/p')
ua=$(printf '%s\n' "$vocab"  | sed -n 's/.* uncheckable_added=\([0-9]*\).*/\1/p')
ng=$(printf '%s\n' "$neigh"  | sed -n 's/^NEIGHBORS=//p')
ic=$(printf '%s\n' "$init"   | sed -n 's/^INIT-FAIL=\([0-9]*\).*/\1/p')

summary_line="broken-links:${b:-?}  external:${ex:-?}/${em:-?}  ignored-targets:${ig:-?}  unresolved:${u:-?}  bad-yaml:${by:-?}  orphans:${orp:-?}  islands:${islands:-?}  missed-links:${ml:-?}  missed-links-added:${mla:--}  no-type:${nt:-?}  stale:${st:-?}  collisions:${col:-?}  unindexed:${unx:-?}  missing-fields:${mf:-?}  dead-ends:${de:-?}  stale-pointers:${sp:-?}  chains:${ch:-?}  wanted:${wp:-?}  inbox:${ib:-?}  drift:${dr:-?}  rubber-stamp:${rs:-?}  dup-keys:${dk:-?}  fm-tabs:${tb:-?}  fm-hash:${hc:-?}  ambig-yaml:${pa:-?}  desc-quality:${pd:-?}  okf-status:${os:-?}  unknown-type:${ut:-?}  uncheckable-added:${ua:-?}  neighbors:${ng:-?}  vendor:${vn:-?}  init-fail:${ic:-?}"
echo "${C}== summary ==${Z}  ${summary_line}"

# Gate-only restores stdout here, so only the verdict lines below print.
[ "$gate_only" = "1" ] && exec 1>&3 3>&-
# Maintenance history: one line per run, newest 200 kept. Best-effort; must never fail the lint.
# Kept inside the git dir in a repo, so it is machine-local and no commit ever carries it.
[ "$gate_only" = "1" ] || {
  gd=$(git -C "$KB" rev-parse --absolute-git-dir 2>/dev/null || true)
  hist_dir="${gd:+$gd/compendium}"; hist_dir="${hist_dir:-$KB/.compendium}"
  mkdir -p "$hist_dir" 2>/dev/null
  hist_file="$hist_dir/lint-history.tsv"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\t%s\n' "$ts" "$summary_line" >>"$hist_file" 2>/dev/null
  tail -n 200 "$hist_file" >"${hist_file}.tmp" 2>/dev/null && mv "${hist_file}.tmp" "$hist_file" 2>/dev/null
} || true
# If the gate counters didn't parse, the CORE line is malformed -> fail closed, don't pass blind.
if [ -z "$b" ] || [ -z "$u" ] || [ -z "$by" ]; then
  echo "lint: error: ${R}FAIL${Z} (could not read lint-core counts; failing closed)"; exit 2
fi
if [ "$b" -gt 0 ] || [ "$u" -gt 0 ] || [ "$by" -gt 0 ]; then
  echo "${R}FAIL${Z} (broken links, unresolved tokens, or malformed YAML frontmatter)"; echo "lint: refused, the wiki fails its gate (see above)" >&2; exit 1
fi
# Duplicate keys, tabs and values cut at ' #' silently corrupt frontmatter in every parser -> hard gate.
# (Counts parsed from the PORT line; if the script crashed they are empty and we stay advisory.)
if [ -n "${dk:-}" ] && [ -n "${tb:-}" ] && { [ "$dk" -gt 0 ] || [ "$tb" -gt 0 ] || [ "${hc:-0}" -gt 0 ]; }; then
  echo "${R}FAIL${Z} (duplicate frontmatter keys, tab indentation, or a value cut at ' #' -- parsers silently drop data)"; echo "lint: refused, the wiki fails its gate (see above)" >&2; exit 1
fi
# Initiative schema, Inbox tombstone and STATE.md word budget: hard-gated the same way, not
# through advisory_budgets (that block is a closed, hardcoded tuple of unrelated counters).
if [ -n "${ic:-}" ] && [ "$ic" -gt 0 ]; then
  echo "${R}FAIL${Z} (initiative schema violations -- see INIT-FAIL lines above)"; echo "lint: refused, the wiki fails its gate (see above)" >&2; exit 1
fi
# A page (a .md carrying type:) inside a configured content dir that git ignores is never
# committed or linted (both iterate tracked files), with no other signal.
if git -C "$KB" rev-parse --git-dir >/dev/null 2>&1; then
  ignored_pages=$("$PY" - "$KB" <<'PY'
import json, os, re, subprocess, sys
kb = sys.argv[1]
try:
    dirs = json.load(open(os.path.join(kb, "wiki.config.json"))).get("content_dirs") or []
except Exception:
    dirs = []
if dirs:
    out = subprocess.run(["git", "ls-files", "-z", "--others", "--ignored", "--exclude-standard",
                          "--", *dirs], cwd=kb, capture_output=True, text=True).stdout
    for rel in sorted(f for f in out.split("\0") if f.endswith(".md")):
        try:
            head = open(os.path.join(kb, rel), encoding="utf-8").read(4096)
        except OSError:
            continue
        m = re.match(r"^---\n(.*?)\n---", head, re.S)
        if m and re.search(r"^type:\s*\S", m.group(1), re.M):
            print(rel)
PY
)
  if [ -n "$ignored_pages" ]; then
    printf '%s\n' "$ignored_pages" | sed 's/^/  IGNORED-PAGE /'
    echo "${R}FAIL${Z} (wiki pages in content_dirs are gitignored, so they are never committed or linted)"; echo "lint: refused, the wiki fails its gate (see above)" >&2; exit 1
  fi
fi
budget_report=$("$PY" - "$KB" "${orp:--1}" "${islands:--1}" "${ml:--1}" "${col:--1}" "${unx:--1}" "${de:--1}" "${em:--1}" "${ig:--1}" "${rs:--1}" "${mla:--1}" "${os:--1}" "${ut:--1}" "${ua:--1}" <<'PY'
import json, os, sys
root, values = sys.argv[1], sys.argv[2:]
names = ("orphan", "islands", "missed_links", "collision", "unindexed", "deadend",
         "external_missing", "ignored_targets", "rubber_stamp", "missed_links_added", "okf_status",
         "unknown_type", "uncheckable_sources_added")
try:
    cfg = json.load(open(os.path.join(root, "wiki.config.json"), encoding="utf-8"))
except (FileNotFoundError, ValueError, OSError):
    cfg = {}
limits = cfg.get("advisory_budgets") if isinstance(cfg, dict) else None
limits = limits if isinstance(limits, dict) else {}
over = []
try:
    for name, raw in zip(names, values):
        limit = limits.get(name)
        if isinstance(limit, int) and limit >= 0 and raw.isdigit() and int(raw) > limit:
            over.append(f"  BUDGET {name}={raw} limit={limit}")
except Exception as exc:  # noqa: BLE001
    print(f"budget check failed: {exc}")
    sys.exit(2)
print("\n".join(over))
sys.exit(1 if over else 0)
PY
)
budget_rc=$?
if [ "$budget_rc" -eq 2 ] || { [ "$budget_rc" -ne 0 ] && [ "$budget_rc" -ne 1 ]; }; then
  printf '%s\n' "$budget_report"
  echo "lint: error: ${R}FAIL${Z} (the budget check could not run; failing closed)"; exit 2
fi
if [ "$budget_rc" -ne 0 ]; then
  printf '%s\n' "$budget_report"
  # Name the pages behind each exceeded counter (gate-only included), so a blocked commit
  # says what to fix, not only by how much.
  for name in $(printf '%s\n' "$budget_report" | sed -n 's/^  BUDGET \([a-z_]*\)=.*/\1/p'); do
    case "$name" in
      orphan)             printf '%s\n' "$core"    | grep '^  ORPHAN ' ;;
      islands)            printf '%s\n' "$graph"   | grep '^  ISLAND' ;;
      missed_links)       printf '%s\n' "$missed"  | grep '^  MISSED-LINK ' ;;
      missed_links_added) printf '%s\n' "$mla_out" | grep '^  MISSED-LINK-ADDED ' ;;
      collision)          printf '%s\n' "$core"    | grep '^  COLLISION ' ;;
      unindexed)          printf '%s\n' "$core"    | grep '^  UNINDEXED ' ;;
      deadend)            printf '%s\n' "$core"    | grep '^  DEADEND ' ;;
      external_missing)   printf '%s\n' "$core"    | grep '^  EXTERNAL ' ;;
      ignored_targets)    printf '%s\n' "$core"    | grep '^  IGNORED-TARGET ' ;;
      rubber_stamp)       printf '%s\n' "$rubber"  | grep '^  RUBBER-STAMP' ;;
      okf_status)         printf '%s\n' "$port"    | grep '^  PORT-STATUS ' ;;
      unknown_type)       printf '%s\n' "$vocab"   | grep '^  UNKNOWN-TYPE ' ;;
      uncheckable_sources_added) printf '%s\n' "$vocab" | grep '^  UNCHECKABLE-ADDED ' ;;
    esac
  done
  echo "${R}FAIL${Z} (configured advisory budget exceeded)"; echo "lint: refused, the wiki fails its gate (see above)" >&2; exit 1
fi
echo "${G}OK${Z} (hard checks clean; warnings advisory)"; exit 0
