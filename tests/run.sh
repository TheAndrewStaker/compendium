#!/usr/bin/env bash
# Test entry point. Runs the section files in tests/sections/ in parallel, each in its own temp
# dir with its output captured, then prints every section's output, a recap of failures,
# per-section durations (slowest first) and the aggregate PASS/FAIL line. Exits nonzero on any
# failed assertion and on any section that ends without reporting (a crash is never green).
#
# Usage: tests/run.sh [-j N] [-q] [--list] [SUBSTR...]
#   -j N      run N sections at once (default: TEST_JOBS, else the CPU count)
#   -q        quiet: print only failures, durations and the totals, not every PASS line
#   --list    list the section names and exit
#   SUBSTR    run only the sections whose file name contains any given substring
#
# Each section sources tests/lib.sh (shared helpers and the fixture wiki) and builds every other
# piece of state it uses, so any one can run alone: bash tests/sections/05-rubber-stamp.sh
# A section with a `# test-run: serial` header line runs alone after the parallel batch.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECDIR="$ROOT/tests/sections"

usage() { sed -n '7,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

jobs_n="${TEST_JOBS:-}"; list=0; quiet=0; filters=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -j) [ "$#" -ge 2 ] || { echo "run.sh: -j needs a number" >&2; exit 2; }; jobs_n="$2"; shift 2 ;;
    -j*) jobs_n="${1#-j}"; shift ;;
    -q|--quiet) quiet=1; shift ;;
    --list) list=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "run.sh: unknown option $1" >&2; usage >&2; exit 2 ;;
    *) filters+=("$1"); shift ;;
  esac
done
if [ -z "$jobs_n" ]; then
  jobs_n=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
fi
case "$jobs_n" in ''|*[!0-9]*|0) echo "run.sh: -j/TEST_JOBS must be a positive integer, got '$jobs_n'" >&2; exit 2 ;; esac

sections=()
for f in "$SECDIR"/*.sh; do
  [ -f "$f" ] || continue
  name="$(basename "$f" .sh)"
  if [ "${#filters[@]}" -gt 0 ]; then
    hit=0
    for s in "${filters[@]}"; do case "$name" in *"$s"*) hit=1 ;; esac; done
    [ "$hit" -eq 1 ] || continue
  fi
  sections+=("$name")
done
if [ "$list" -eq 1 ]; then
  [ "${#sections[@]}" -gt 0 ] && printf '%s\n' "${sections[@]}"
  exit 0
fi
if [ "${#sections[@]}" -eq 0 ]; then
  echo "run.sh: no section matches: ${filters[*]:-}" >&2; exit 2
fi

# Same temp-path handling as tests/lib.sh: the mixed C:/... form on Git Bash.
if command -v cygpath >/dev/null 2>&1; then
  TMPDIR="$(cygpath -m "${TMPDIR:-/tmp}")"; export TMPDIR
fi
RUN="$(mktemp -d)"
trap 'rm -rf "$RUN"' EXIT

# Milliseconds since the epoch: EPOCHREALTIME on bash 5, whole seconds on older shells.
now_ms() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local t="${EPOCHREALTIME//[.,]/}"; echo $(( 10#$t / 1000 ))
  else
    echo $(( $(date +%s) * 1000 ))
  fi
}
fmt_s() { printf '%d.%01ds' $(( $1 / 1000 )) $(( ($1 % 1000) / 100 )); }

# run_one <name>: one section in its own temp dir; output to its log, rc and duration to status.
run_one() {
  local name="$1" d="$RUN/$1" s e rc res
  mkdir -p "$d/tmp"
  s=$(now_ms)
  ( cd "$ROOT" && TMPDIR="$d/tmp" bash "$SECDIR/$name.sh" ) >"$d/log" 2>&1 </dev/null
  rc=$?
  e=$(now_ms)
  printf '%s %s\n' "$rc" "$(( e - s ))" > "$d/status"
  res=$(grep '^SECTION-RESULT ' "$d/log" | tail -1)
  printf '  done  %-32s %7s  rc=%s  %s\n' "$name" "$(fmt_s $(( e - s )))" "$rc" "${res#SECTION-RESULT }"
}

# A section whose header carries `# test-run: serial` asserts wall-clock bounds, so it runs
# alone after the parallel batch rather than racing a fully loaded machine.
parallel=(); serial=()
for name in "${sections[@]}"; do
  if grep -q '^# test-run: serial' "$SECDIR/$name.sh"; then serial+=("$name"); else parallel+=("$name"); fi
done

total_s=$(now_ms)
echo "running ${#sections[@]} section(s): ${#parallel[@]} parallel ($jobs_n at a time), ${#serial[@]} serial"
for name in ${parallel[@]+"${parallel[@]}"}; do
  while [ "$(jobs -rp | wc -l | tr -d ' ')" -ge "$jobs_n" ]; do sleep 0.1; done
  run_one "$name" &
done
wait
for name in ${serial[@]+"${serial[@]}"}; do run_one "$name"; done
total_ms=$(( $(now_ms) - total_s ))

pass=0; fail=0; crashed=(); failed=(); durations=""
for name in "${sections[@]}"; do
  d="$RUN/$name"
  rc=99; ms=0
  [ -f "$d/status" ] && read -r rc ms < "$d/status"
  res=$(grep '^SECTION-RESULT ' "$d/log" 2>/dev/null | tail -1)
  p=0; fl=0
  if [ -n "$res" ]; then
    p=$(printf '%s\n' "$res" | sed -n 's/.*pass=\([0-9]*\).*/\1/p')
    fl=$(printf '%s\n' "$res" | sed -n 's/.*fail=\([0-9]*\).*/\1/p')
  fi
  pass=$(( pass + p )); fail=$(( fail + fl ))
  # A section is crashed when it never reached finish(), or exited nonzero with nothing failed.
  if [ -z "$res" ] || { [ "$rc" -ne 0 ] && [ "$fl" -eq 0 ]; }; then crashed+=("$name (rc=$rc)"); fi
  [ "$fl" -gt 0 ] && failed+=("$name")
  durations="$durations$ms $name"$'\n'
  if [ "$quiet" -eq 0 ]; then
    echo
    echo "=== $name ($(fmt_s "$ms")) ==="
    grep -v '^SECTION-RESULT ' "$d/log" 2>/dev/null
  fi
done

if [ "$fail" -gt 0 ] || [ "${#crashed[@]}" -gt 0 ]; then
  echo
  echo "--- failures ---"
  for name in ${failed[@]+"${failed[@]}"}; do
    grep '^FAIL  ' "$RUN/$name/log" | sed "s|^|[$name] |"
  done
  for c in ${crashed[@]+"${crashed[@]}"}; do
    n="${c%% *}"
    echo "[$c] CRASHED: ended without its SECTION-RESULT line; last lines:"
    tail -5 "$RUN/$n/log" 2>/dev/null | sed 's/^/    /'
  done
fi

echo
echo "--- section durations (slowest first; wall $(fmt_s "$total_ms"), -j $jobs_n) ---"
printf '%s' "$durations" | sort -rn | while read -r ms name; do
  [ -n "$name" ] && printf '  %8s  %s\n' "$(fmt_s "$ms")" "$name"
done

echo
[ "${#crashed[@]}" -gt 0 ] && echo "  CRASHED SECTIONS: ${#crashed[@]}"
echo "======================================"
echo "  PASS=$pass  FAIL=$fail"
echo "======================================"
[ "$fail" -eq 0 ] && [ "${#crashed[@]}" -eq 0 ]
