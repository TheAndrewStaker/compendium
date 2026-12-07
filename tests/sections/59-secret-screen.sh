#!/usr/bin/env bash
# Narrow secret screen: key material on ADDED lines refuses the commit gate and stage-source.
# Canaries are built at run time, so no real-looking key sits in the repository.
# Sourced setup (tests/lib.sh) gives CORE, H, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

rep() { python3 -c 'import sys; print(sys.argv[1]*int(sys.argv[2]), end="")' "$1" "$2"; }
PEM="-----BEGIN ""RSA"" PRIVATE KEY-----"
GHP="gh""p_$(rep a 36)"
GHPAT="github""_pat_$(rep b 30)"
ANT="sk-""ant-$(rep c 30)"
AWS="AK""IA$(rep A 16)"

BASE="$(mktemp -d)/wiki"
mkdir -p "$BASE/concepts"
printf -- '---\ntype: index\ntitle: Index\n---\n[c](concepts/a.md)\n' > "$BASE/KNOWLEDGE.md"
printf -- '---\ntype: concept\ntitle: A\nstale_after: 2099-01-01\n---\nback to [index](../KNOWLEDGE.md)\n' > "$BASE/concepts/a.md"
printf '%s\n' "old line with $AWS already committed" >> "$BASE/concepts/a.md"
git -C "$BASE" init -q
git -C "$BASE" -c user.name=t -c user.email=t@t add -A
git -C "$BASE" -c user.name=t -c user.email=t@t commit -qm base >/dev/null
# fresh <name>: a copy of the committed base wiki
fresh() { rm -rf "$BASE.$1"; cp -R "$BASE" "$BASE.$1"; printf '%s' "$BASE.$1"; }
gate() { WIKI_CHECK_INDEX=1 WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$1" 2>&1; }

SW="$(fresh quiet)"
printf 'an unrelated edit\n' >> "$SW/concepts/a.md"
git -C "$SW" add -A
out=$(gate "$SW"); rc=$?
assert "a committed key does not fail an unrelated commit" "0" "$rc"

i=0
for pair in "private-key:$PEM" "github-token:$GHP" "github-token:$GHPAT" "anthropic-key:$ANT" "aws-access-key-id:$AWS"; do
  i=$((i + 1))
  rule="${pair%%:*}"; canary="${pair#*:}"
  SW="$(fresh case$i)"
  printf 'safe line\ntoken is %s here\n' "$canary" >> "$SW/concepts/a.md"
  git -C "$SW" add -A
  out=$(gate "$SW"); rc=$?
  assert "$rule: a staged addition fails the gate" "1" "$rc"
  assert_contains "$rule: the gate names rule and line" "SECRET-ADDED $rule concepts/a.md:" "$out"
  assert "$rule: the matching text is never printed" "0" "$(printf '%s' "$out" | grep -cF -- "${canary:0:14}")"
done

SW="$(fresh lookalike)"
printf 'the deploy token starts with ghp_ and a key is sk-ant- shaped; AKIA alone; ghp_short\n' >> "$SW/concepts/a.md"
git -C "$SW" add -A
out=$(gate "$SW"); rc=$?
assert "prefixes alone and short look-alikes pass" "0" "$rc"

echo "--- stage-source refuses key material, and its source-ref ---"
ST="$(mktemp -d)"; mkdir -p "$ST/wiki"; git -C "$ST/wiki" init -q
printf 'notes\nkey %s\n' "$GHP" > "$ST/leaky.txt"
err=$(python3 "$H/stage-source.py" --root "$ST/wiki" --source "$ST/leaky.txt" --destination sources/leaky.txt 2>&1); rc=$?
assert "a source with key material is refused" "4" "$rc"
assert_contains "naming rule and line" "github-token at leaky.txt:2" "$err"
assert "without the text" "0" "$(printf '%s' "$err" | grep -cF -- "${GHP:0:14}")"
assert "nothing was copied" "no" "$([ -e "$ST/wiki/sources/leaky.txt" ] && echo yes || echo no)"
assert "nothing was recorded" "no" "$([ -e "$ST/wiki/.compendium/ingest-ledger.jsonl" ] && echo yes || echo no)"
printf 'clean\n' > "$ST/clean.txt"
err=$(python3 "$H/stage-source.py" --root "$ST/wiki" --source "$ST/clean.txt" --destination sources/clean.txt --source-ref "https://x.example/?k=$ANT" 2>&1); rc=$?
assert "a key in the source-ref is refused" "4" "$rc"
assert_contains "naming the field" "anthropic-key at --source-ref:1" "$err"
python3 "$H/stage-source.py" --root "$ST/wiki" --source "$ST/clean.txt" --destination sources/clean.txt >/dev/null 2>&1; rc=$?
assert "a clean source still stages" "0" "$rc"
rm -rf "$(dirname "$BASE")" "$ST"
finish
