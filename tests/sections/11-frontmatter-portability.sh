#!/usr/bin/env bash
# frontmatter portability lint, ' #' cuts, status enum, description length, neighbor-scope reconcile nudge.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- frontmatter portability lint ---"
PORT_W="$(mktemp -d)/wiki"
mkdir -p "$PORT_W/concepts"
printf '%s\n' '---' 'type: concept' 'title: Bad' 'title: Dup' '	tabbed: x' 'publish: no' \
  'tag: [a]' 'cssclass: wide' 'tags:' '' '- listed' 'description: >-' '  folded away' '---' 'body' \
  > "$PORT_W/concepts/bad.md"
printf '%s\n' '---' 'type: concept' 'title: Good' \
  'description: "quoted: safe # not a comment"' 'tags: [a, b]' '---' 'body' \
  > "$PORT_W/concepts/good.md"
git -C "$PORT_W" init -q && git -C "$PORT_W" add -A
port=$(python3 "$H/frontmatter-portability.py" "$PORT_W")
port_machine=$(printf '%s\n' "$port" | tail -1)
assert_contains "portability flags duplicate key" "PORT-DUPKEY" "$port"
assert_contains "portability flags tab indentation" "PORT-TAB" "$port"
assert_contains "portability flags Norway-problem scalar" "PORT-AMBIG" "$port"
assert_contains "singular tag advises the real plural" "use plural 'tags:'" "$port"
assert_contains "singular cssclass advises cssclasses" "use plural 'cssclasses:'" "$port"
assert_contains "folded description flagged" "PORT-DESC" "$port"
assert_contains "machine line counts the dup key" "dupkey=1" "$port_machine"
assert_contains "quoted colon-hash value is not TITLECOLON" "titlecolon=0" "$port_machine"
assert_contains "blank line before block list is a valid list" "nonlist=0" "$port_machine"
bash "$H/lint.sh" "$PORT_W" >/dev/null 2>&1; rc=$?
assert "dup-key/tab hard gate fails lint" "1" "$rc"

echo "--- a value cut at ' #' is flagged and hard-gated; quoted or mid-word '#' is fine ---"
HW="$(mktemp -d)/wiki"
mkdir -p "$HW/concepts"
printf '%s\n' '---' 'type: concept' 'title: Fine' 'description: "PR #12 quoted"' 'aliases: [c#]' 'tags:' '  - "#chan"' '---' 'see [cut](cut.md)' > "$HW/concepts/fine.md"
printf '%s\n' '---' 'type: concept' 'title: Review of PR #12' 'tags:' '  - #chan' '---' 'see [fine](fine.md)' > "$HW/concepts/cut.md"
git -C "$HW" init -q && git -C "$HW" add -A
hp=$(python3 "$H/frontmatter-portability.py" "$HW")
assert_contains "a title cut at ' #' is flagged" "PORT-HASH concepts/cut.md ('title: Review of PR #12'" "$hp"
assert_contains "a list item starting '#' is flagged" "PORT-HASH concepts/cut.md ('- #chan'" "$hp"
assert "quoted values and mid-word '#' are not" "0" "$(printf '%s\n' "$hp" | grep -c 'PORT-HASH concepts/fine.md')"
hl=$(WIKI_LINT_GATE_ONLY=1 bash "$H/lint.sh" "$HW" 2>&1); rc=$?
assert "it fails the commit gate" "1" "$rc"
assert_contains "naming the line" "PORT-HASH concepts/cut.md" "$hl"
rm -rf "$(dirname "$HW")"

echo "--- status: is OKF's lifecycle enum; other values are flagged, every wiki's gate refuses it ---"
STAT_W="$(mktemp -d)/wiki"
mkdir -p "$STAT_W/concepts"
printf '%s\n' '---' 'type: concept' 'title: Free' 'status: "EXECUTED, see log"' '---' 'body' > "$STAT_W/concepts/free.md"
printf '%s\n' '---' 'type: concept' 'title: Enum' 'status: draft' '---' 'body' > "$STAT_W/concepts/enum.md"
git -C "$STAT_W" init -q && git -C "$STAT_W" add -A
stat_port=$(python3 "$H/frontmatter-portability.py" "$STAT_W")
assert_contains "a free-text status is flagged" "PORT-STATUS concepts/free.md" "$stat_port"
assert "an enum status is not flagged" "0" "$(printf '%s\n' "$stat_port" | grep -c 'PORT-STATUS concepts/enum.md')"
assert_contains "machine line counts it" "status=1" "$(printf '%s\n' "$stat_port" | tail -1)"
stat_lint=$(bash "$H/lint.sh" "$STAT_W" 2>&1); rc=$?
assert "a free-text status refuses the gate with no config" "1" "$rc"
assert_contains "the verdict names the okf-status rule" "ERROR okf-status=" "$stat_lint"
assert_contains "the gate names the page" "PORT-STATUS concepts/free.md" "$stat_lint"
# the fixture is also orphaned and undated: --baseline lists every failing page under lint_skip
python3 "$H/lint.py" --baseline "$STAT_W" >/dev/null
assert "baseline lists the free-text status page under okf-status" "yes" \
  "$(python3 -c "import json,sys; print('yes' if 'concepts/free.md' in json.load(open(sys.argv[1]))['lint_skip'].get('okf-status',[]) else 'no')" "$STAT_W/wiki.config.json")"
stat_lint=$(bash "$H/lint.sh" "$STAT_W" 2>&1); rc=$?
assert "with the page in lint_skip the gate passes" "0" "$rc"
assert "and the skipped finding is not printed" "0" "$(printf '%s\n' "$stat_lint" | grep -c 'PORT-STATUS concepts/free.md')"
rm -rf "$(dirname "$STAT_W")"

echo "--- description length is an outlier guard, not a house style ---"
# The description is indexed at 2x weight, so a threshold set inside a healthy corpus's
# spread pushes authors to truncate, which deletes ranked terms. Default sits above it.
DESC_W="$(mktemp -d)/wiki"
mkdir -p "$DESC_W/concepts"
mid=$(python3 -c "print('word ' * 50)")          # ~250 chars: normal for a dense page
huge=$(python3 -c "print('word ' * 120)")        # ~600 chars: a pasted paragraph
printf -- '---\ntype: concept\ntitle: Mid\ndescription: %s\n---\nbody\n' "$mid" > "$DESC_W/concepts/mid.md"
git -C "$DESC_W" init -q && git -C "$DESC_W" add -A
assert_contains "a 250-char description is not flagged" "desc=0" \
  "$(python3 "$H/frontmatter-portability.py" "$DESC_W" | tail -1)"
printf -- '---\ntype: concept\ntitle: Huge\ndescription: %s\n---\nbody\n' "$huge" > "$DESC_W/concepts/huge.md"
git -C "$DESC_W" add -A
huge_out=$(python3 "$H/frontmatter-portability.py" "$DESC_W")
assert_contains "a 600-char description is flagged" "desc=1" "$(printf '%s\n' "$huge_out" | tail -1)"
assert_contains "the advice is to rewrite, not truncate" "do not truncate" "$huge_out"
printf '{"desc_max_chars": 200}\n' > "$DESC_W/wiki.config.json"
assert_contains "the threshold is per-wiki configurable" "desc=2" \
  "$(python3 "$H/frontmatter-portability.py" "$DESC_W" | tail -1)"
printf '{"desc_max_chars": 0}\n' > "$DESC_W/wiki.config.json"
assert_contains "0 disables the length check" "desc=0" \
  "$(python3 "$H/frontmatter-portability.py" "$DESC_W" | tail -1)"
# a folded description is a real break and stays flagged whatever the length setting is
printf -- '---\ntype: concept\ntitle: Folded\ndescription: >-\n  folded away\n---\nbody\n' \
  > "$DESC_W/concepts/folded.md"
git -C "$DESC_W" add -A
assert_contains "a folded description is still a defect with length off" "desc=1" \
  "$(python3 "$H/frontmatter-portability.py" "$DESC_W" | tail -1)"
rm -rf "$(dirname "$DESC_W")"

echo "--- neighbor-scope reconcile nudge ---"
NB_W="$(mktemp -d)/wiki"
mkdir -p "$NB_W/concepts"
printf '%s\n' '---' 'type: concept' 'title: A' '---' 'links [B](b.md)' > "$NB_W/concepts/a.md"
printf '%s\n' '---' 'type: concept' 'title: B' '---' 'body' > "$NB_W/concepts/b.md"
git -C "$NB_W" init -q && git -C "$NB_W" add -A \
  && git -C "$NB_W" -c user.email=t@test -c user.name=t commit -qm base
printf 'edited\n' >> "$NB_W/concepts/b.md"
git -C "$NB_W" add concepts/b.md
nb=$(python3 "$H/neighbor-scope.py" "$NB_W")
assert_contains "neighbor lists the unedited inbound linker" "NEIGHBOR concepts/a.md links concepts/b.md" "$nb"
assert_contains "neighbor machine line counts one" "NEIGHBORS=1" "$nb"
python3 "$H/neighbor-scope.py" --range >/dev/null 2>&1; rc=$?
assert "dangling --range is a usage error" "2" "$rc"

finish
