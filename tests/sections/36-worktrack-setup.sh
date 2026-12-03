#!/usr/bin/env bash
# worktrack setup (--stage / --finish), status, payload protection; core wiki-vendor's cleanup
# of files the previous install delivered (VENDOR-ORPHAN for edited ones); LEGACY evidence (a
# wiki scaffolded from the old template is NOT flagged; real usage is).
# Sourced setup (tests/lib.sh) gives CORE, H, WT, X, assert helpers.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"
WTC() { python3 "$WT/bin/worktrack" "$@" 2>&1; }

new_wiki() { # new_wiki <dir>: a scaffolded, vendored, committed core-only wiki
  python3 "$CORE/bin/wiki-scaffold" "$1" >/dev/null 2>&1
  git -C "$1" init -q; git -C "$1" config user.name t; git -C "$1" config user.email t@t
  git -C "$1" config core.hooksPath hooks
  git -C "$1" add -A; git -C "$1" commit -qm init >/dev/null 2>&1
}

echo "--- stage, idempotence, finish, status ---"
SW="$(mktemp -d)/wiki"; new_wiki "$SW"
assert "a fresh core-only wiki commits cleanly" "" "$(git -C "$SW" status --porcelain)"
assert "and is not flagged as missing work tracking" "" "$(python3 "$H/ext.py" legacy "$SW")"
out=$(WTC status --root "$SW"); rc=$?
assert "status before setup: not installed" "1" "$rc"
WTC setup --stage --root "$SW" >/dev/null
snap() { (cd "$SW" && cat wiki.config.json AGENTS.md STATE.md .gitignore 2>/dev/null | python3 -c 'import hashlib,sys; print(hashlib.sha1(sys.stdin.buffer.read()).hexdigest())'); }
s1=$(snap); WTC setup --stage --root "$SW" >/dev/null; s2=$(snap)
assert "stage is idempotent" "$s1" "$s2"
assert "the extension is registered" "ok" "$(python3 "$H/ext.py" list "$SW" | awk -F'\t' '$1=="worktrack"{print $4}')"
assert "initiatives/ is a content dir" "yes" "$(grep -q '"initiatives/"' "$SW/wiki.config.json" && echo yes || echo no)"
assert "core's own content dirs are kept" "yes" "$(grep -q '"entities/"' "$SW/wiki.config.json" && echo yes || echo no)"
assert "one marked section in AGENTS.md" "1" "$(grep -c 'worktrack:begin' "$SW/AGENTS.md")"
assert "the board block in STATE.md" "1" "$(grep -c 'board:begin' "$SW/STATE.md")"
out=$(WTC setup --finish --root "$SW"); rc=$?
assert "finish commits" "0" "$rc"
assert "the tree is clean after finish" "" "$(git -C "$SW" status --porcelain)"
assert "lint is green after setup" "0" "$(bash "$SW/hooks/lint.sh" "$SW" >/dev/null 2>&1; echo $?)"
assert "status: current" "WORKTRACK current" "$(WTC status --root "$SW" | tail -1)"

echo "--- finish commits in a wiki whose .gitignore keeps AGENTS.md out of git ---"
GW="$(mktemp -d)/wiki"; new_wiki "$GW"
git -C "$GW" rm -q --cached AGENTS.md; printf 'AGENTS.md\n' >> "$GW/.gitignore"
git -C "$GW" add .gitignore; git -C "$GW" commit -qm "ignore AGENTS.md" --no-verify
WTC setup --stage --root "$GW" >/dev/null
out=$(WTC setup --finish --root "$GW"); rc=$?
assert "finish commits" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | tail -3
rm -rf "$(dirname "$GW")"

echo "--- a malformed config stops setup before it changes anything ---"
BW="$(mktemp -d)/wiki"; new_wiki "$BW"; printf '{"broken": \n' > "$BW/wiki.config.json"
out=$(WTC setup --stage --root "$BW"); rc=$?
assert "stage refuses" "1" "$rc"
assert_contains "and says which file" "wiki.config.json is not valid JSON" "$out"
assert "no payload was copied" "no" "$([ -d "$BW/.wiki/ext/worktrack" ] && echo yes || echo no)"
rm -rf "$(dirname "$BW")"

echo "--- a retried finish carries pages an earlier, refused finish relinked ---"
printf -- '---\ntype: concept\ntitle: Notes\n---\nSee [board](../hooks/board.py).\n' > "$SW/concepts/relinked.md"
printf -- '- [relinked](relinked.md)\n' >> "$SW/concepts/index.md"
git -C "$SW" add -A; git -C "$SW" commit -qm "old link" --no-verify
sed -i.bak 's#(../hooks/board.py)#(../.wiki/ext/worktrack/board.py)#' "$SW/concepts/relinked.md"; rm -f "$SW/concepts/relinked.md.bak"
out=$(WTC setup --finish --root "$SW"); rc=$?
assert "the retry commits" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | tail -5
assert "the relinked page is in the commit" "" "$(git -C "$SW" status --porcelain concepts/relinked.md)"
printf '# local edit\n' >> "$SW/.wiki/ext/worktrack/board.py"
assert "status names a payload edited in the wiki" "WORKTRACK ahead" "$(WTC status --root "$SW" | tail -1)"
assert_contains "vendor-check reports it" "EXT-MODIFIED .wiki/ext/worktrack/board.py" "$(python3 "$SW/hooks/vendor-check.py" "$SW")"
out=$(WTC setup --stage --root "$SW")
assert_contains "re-staging keeps the edit and says so" "EXT-ORPHAN .wiki/ext/worktrack/board.py" "$out"
assert "the edit survived" "1" "$(grep -c '# local edit' "$SW/.wiki/ext/worktrack/board.py")"
printf 'mine\n' > "$SW/.wiki/ext/worktrack/my-helper.py"
out=$(WTC setup --stage --root "$SW")
assert "a file the user added to the payload dir survives setup" "yes" \
  "$([ -f "$SW/.wiki/ext/worktrack/my-helper.py" ] && echo yes || echo no)"
assert_contains "and is reported" "EXT-ORPHAN .wiki/ext/worktrack/my-helper.py" "$out"

echo "--- finish refuses before the core refresh; stage reads core defaults from the installed core ---"
# A wiki whose engine predates the defaults (vendored before VENDOR.manifest, or none at all):
# stage reads them from the core plugin being installed, so the list is complete, not guessed.
NW="$(mktemp -d)/wiki"; mkdir -p "$NW"; printf -- '---\ntype: index\ntitle: K\n---\n' > "$NW/KNOWLEDGE.md"
out=$(WTC setup --stage --root "$NW"); rc=$?
assert "stage succeeds from the installed core's defaults" "0" "$rc"
assert_contains "and keeps core's folders in content_dirs" '"concepts/"' "$(cat "$NW/wiki.config.json")"
assert_contains "plus the add-on's" '"initiatives/"' "$(cat "$NW/wiki.config.json")"
# With no core anywhere (an add-on copy with no core beside it, nothing in WIKI_CORE_LIB) it
# still refuses rather than write a partial list.
LONE="$(mktemp -d)/addon"; cp -r "$WT" "$LONE"
NW2="$(mktemp -d)/wiki"; mkdir -p "$NW2"; printf -- '---\ntype: index\ntitle: K\n---\n' > "$NW2/KNOWLEDGE.md"
out=$(WIKI_CORE_LIB= python3 "$LONE/bin/worktrack" setup --stage --root "$NW2" 2>&1); rc=$?
assert "with no core to read, stage refuses" "1" "$rc"
assert "and writes no content_dirs" "no" "$(grep -q content_dirs "$NW2/wiki.config.json" 2>/dev/null && echo yes || echo no)"
rm -rf "$(dirname "$LONE")" "$(dirname "$NW2")"
out=$(WTC setup --finish --root "$NW"); rc=$?
assert "finish refuses while the core engine is not refreshed" "1" "$rc"
assert_contains "and says what to run" "wiki-vendor --install" "$out"

echo "--- an allowlist .gitignore gets !/.wiki/ ---"
AW="$(mktemp -d)/wiki"; new_wiki "$AW"
printf '/*\n!/.gitignore\n!/*.md\n!/wiki.config.json\n!/hooks/\n!/bin/\n!/entities/\n' > "$AW/.gitignore"
WTC setup --stage --root "$AW" >/dev/null
assert "the payload is not ignored after stage" "1" \
  "$(git -C "$AW" check-ignore -q --no-index .wiki/ext/worktrack/ext.json; echo $?)"

echo "--- core vendor cleanup ---"
VW="$(mktemp -d)/wiki"; new_wiki "$VW"
printf 'old\n' > "$VW/hooks/retired.py"; printf 'old\n' > "$VW/hooks/edited.py"
h=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(b"old\n").hexdigest())')
printf '%s  hooks/retired.py\n%s  hooks/edited.py\n%s  ../outside.txt\n%s  hooks/../../outside.txt\n' "$h" "$h" "$h" "$h" >> "$VW/hooks/VENDOR.manifest"
printf 'old\n' > "$(dirname "$VW")/outside.txt"
printf 'mine\n' > "$VW/hooks/edited.py"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$VW" 2>&1)
assert "a retired, unedited engine file is removed" "no" "$([ -f "$VW/hooks/retired.py" ] && echo yes || echo no)"
assert "an edited one is kept" "yes" "$([ -f "$VW/hooks/edited.py" ] && echo yes || echo no)"
assert_contains "and reported" "VENDOR-ORPHAN hooks/edited.py" "$out"
assert "a manifest entry outside hooks/ and bin/ is never touched" "yes" \
  "$([ -f "$(dirname "$VW")/outside.txt" ] && echo yes || echo no)"

echo "--- LEGACY evidence ---"
LW="$(mktemp -d)/wiki"; new_wiki "$LW"
mkdir -p "$LW/initiatives" "$LW/open-asks"
printf -- '---\ntype: index\n---\n- [x](x.md)\n' > "$LW/open-asks/index.md"
printf -- '---\ntype: index\ntitle: type: initiative\n---\n' > "$LW/initiatives/index.md"
assert "index pages alone are not evidence" "" "$(python3 "$H/ext.py" legacy "$LW")"
mkdir -p "$LW/journal"; printf 'Dear diary, a plain journal.\n' > "$LW/journal/2026-01-01.md"
assert "a personal journal is not evidence" "" "$(python3 "$H/ext.py" legacy "$LW")"
mkdir -p "$LW/initiatives/sub"; printf -- '---\ntype: initiative\ntitle: N\n---\n' > "$LW/initiatives/sub/n.md"
assert_contains "a nested initiative page is" "worktrack is not running" "$(python3 "$H/ext.py" legacy "$LW")"
rm -r "$LW/initiatives/sub"
printf -- '- 09:30 · alpha · shipped it\n' > "$LW/journal/2026-01-02.md"
assert_contains "a journal line in the add-on's format is" "worktrack is not running" "$(python3 "$H/ext.py" legacy "$LW")"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$LW" 2>&1); rc=$?
assert "core re-vendor refuses then" "3" "$rc"
assert_contains "naming the fix" "worktrack-setup" "$out"
assert_contains "the old engine's gate codes are recognised meanwhile" "INIT-FAIL" "$(python3 "$H/ext.py" gate-codes "$LW")"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$LW" --force-core-only 2>&1); rc=$?
assert "--force-core-only overrides" "0" "$rc"
assert_contains "and records the choice" "extensions_declined" "$(cat "$LW/wiki.config.json")"
assert "the warning stops once declined" "" "$(python3 "$H/ext.py" legacy "$LW")"
out=$(python3 "$CORE/bin/wiki-vendor" --install "$LW" 2>&1); rc=$?
assert "and later refreshes need no flag" "0" "$rc"

echo "--- installed queue expiry commits; a refused commit undoes only its own writes ---"
EW="$(mktemp -d)/wiki"; new_wiki "$EW"
WTC setup --stage --root "$EW" >/dev/null; python3 "$CORE/bin/wiki-vendor" --install "$EW" >/dev/null 2>&1
WTC setup --finish --root "$EW" >/dev/null
python3 - "$EW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); s = c.setdefault("initiative_schema", {})
s.update({"owner": "owner", "queue_dated": True, "queue_self_label": "self", "queue_self_expire_days": 60})
s["waiting_on"] = sorted(set(s.get("waiting_on", ["none"])) | {"none", "owner"})
json.dump(c, open(p, "w"), indent=2)
PY
today=$(date +%F)
printf -- '---\ntype: open-asks\ntitle: q\n---\n\n- [x] %s · self · done item\n- [ ] %s · self · open item\n' "$today" "$today" > "$EW/open-asks/owner.md"
printf -- '- [Owner](owner.md)\n' >> "$EW/open-asks/index.md"
git -C "$EW" add -A; git -C "$EW" commit -qm "queue" --no-verify
EX="$EW/.wiki/ext/worktrack/queue-expire.py"
python3 "$EX" "$EW" --commit >/dev/null 2>&1; rc=$?
assert "installed expiry commits" "0" "$rc"
assert "the checked item left the queue" "0" "$(grep -c 'done item' "$EW/open-asks/owner.md")"
assert "and the tree is clean (archive, journal and its index committed)" "" "$(git -C "$EW" status --porcelain)"
printf -- '- [x] %s · self · second done\n' "$today" >> "$EW/open-asks/owner.md"
git -C "$EW" add -A; git -C "$EW" commit -qm "queue 2" --no-verify
cp "$EW/bin/wiki-commit" "$EW/wiki-commit.real"
printf '#!/usr/bin/env python3\nimport sys\nopen(sys.argv[2] + "/journal/%s.md", "a").write("- other session line\\n")\nsys.exit(1)\n' "$today" > "$EW/bin/wiki-commit"
q0=$(cat "$EW/open-asks/owner.md"); a0=$(cat "$EW/archive/$(date +%Y-%m).md")
python3 "$EX" "$EW" --commit >/dev/null 2>&1; rc=$?
mv "$EW/wiki-commit.real" "$EW/bin/wiki-commit"
assert "a refused expiry exits 1" "1" "$rc"
assert "the queue is restored" "$q0" "$(cat "$EW/open-asks/owner.md")"
assert "the archive is restored" "$a0" "$(cat "$EW/archive/$(date +%Y-%m).md")"
assert "another session's journal line survives" "1" "$(grep -c 'other session line' "$EW/journal/$today.md")"
assert "this run's journal line is gone" "1" "$(grep -c 'archived 1' "$EW/journal/$today.md")"

echo "--- the board in a commit comes from what is committed, not another session's working tree ---"
mki() { printf -- '---\ntype: initiative\ntitle: %s\nassignment_kind: self\nassignment_status: active\nnext: %s\nwaiting_on: none\n---\nBody.\n' "$1" "$2" > "$EW/initiatives/$1.md"; printf -- '- [%s](%s.md)\n' "$1" "$1" >> "$EW/initiatives/index.md"; }
mki alpha "alpha committed step"; mki beta "beta committed step"
(cd "$EW" && python3 bin/wiki-commit -m "two initiatives" --all >/dev/null 2>&1)
sed -i.bak 's/alpha committed step/alpha DRAFT step/' "$EW/initiatives/alpha.md"; rm -f "$EW/initiatives/alpha.md.bak"
printf '\nProse another session is writing.\n' >> "$EW/STATE.md"
sed -i.bak 's/beta committed step/beta new step/' "$EW/initiatives/beta.md"; rm -f "$EW/initiatives/beta.md.bak"
(cd "$EW" && python3 bin/wiki-commit -m "beta only" initiatives/beta.md >/dev/null 2>&1); rc=$?
assert "a commit naming only beta succeeds" "0" "$rc"
head_state=$(git -C "$EW" show HEAD:STATE.md)
assert_contains "the committed board has beta's new step" "beta new step" "$head_state"
assert "and not alpha's uncommitted draft" "0" "$(printf '%s\n' "$head_state" | grep -c 'alpha DRAFT')"
assert "nor the other session's prose" "0" "$(printf '%s\n' "$head_state" | grep -c 'Prose another session')"
assert "the other session's prose stays in the working tree" "1" "$(grep -c 'Prose another session' "$EW/STATE.md")"
assert "alpha's draft stays uncommitted" " M initiatives/alpha.md" "$(git -C "$EW" status --porcelain -- initiatives/alpha.md)"

echo "--- wiki-fm and the gate agree: priority, queue cap, board entry; the gate reads the staged config ---"
python3 - "$EW/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p)); s = c["initiative_schema"]
s.update({"queue_max": 4, "active_max": 3, "next_max_words": 6,
          "assignment_kind": ["self"], "assignment_status": ["planning", "active", "parked", "done"]})
json.dump(c, open(p, "w"), indent=2)
PY
(cd "$EW" && python3 bin/wiki-commit -m "caps" wiki.config.json >/dev/null 2>&1)
FM() { (cd "$EW" && python3 bin/wiki-fm set "$@" 2>&1); }
out=$(FM initiatives/alpha.md priority=--1 priority_set=2026-01-01); rc=$?
assert "wiki-fm refuses a priority that is not 1-9" "1" "$([ "$rc" != 0 ] && echo 1)"
FM initiatives/alpha.md priority=3 priority_set=2026-01-01 >/dev/null
out=$(FM initiatives/alpha.md priority=1); rc=$?
assert_contains "a priority change without a new priority_set is refused" "priority_set" "$out"
out=$(FM initiatives/alpha.md priority=1 priority_set=2026-01-02); rc=$?
assert "with the date of the owner's statement it is accepted" "0" "$rc"
printf -- '- [ ] %s · self · one\n- [ ] %s · self · two\n' "$today" "$today" >> "$EW/open-asks/owner.md"
(cd "$EW" && python3 bin/wiki-commit -m "fill queue" --all >/dev/null 2>&1)
assert "the queue is full and committed" "" "$(git -C "$EW" status --porcelain)"
out=$(FM initiatives/beta.md waiting_on=owner "ask=needs a call"); rc=$?
assert_contains "wiki-fm refuses an ask that overfills the owner queue" "queue_max" "$out"
mki gamma "g"; mki delta "d"
printf -- '---\ntype: initiative\ntitle: delta\nassignment_kind: self\nassignment_status: active\nboard: false\nnext: d\nwaiting_on: none\n---\nBody.\n' > "$EW/initiatives/delta.md"
(cd "$EW" && python3 bin/wiki-commit -m "gamma, delta off board" --all >/dev/null 2>&1)
out=$(FM initiatives/delta.md board=true); rc=$?
assert_contains "putting an active page on a full board is refused, as the gate would" "active_max" "$out"
out=$(FM initiatives/gamma.md 'next=one two three four five six seven eight'); rc=$?
assert_contains "the word cap holds" "cap" "$out"
cp "$EW/wiki.config.json" "$EW/cfg.keep"; cp "$EW/initiatives/gamma.md" "$EW/gamma.keep"
python3 -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c.pop('initiative_schema'); json.dump(c,open(p,'w'))" "$EW/wiki.config.json"
sed -i.bak 's/^assignment_status: active/assignment_status: nonsense/' "$EW/initiatives/gamma.md"; rm -f "$EW/initiatives/gamma.md.bak"
out=$(cd "$EW" && python3 bin/wiki-commit -m "bad status" initiatives/gamma.md 2>&1); rc=$?
assert "an unstaged config edit cannot switch the gate off for a commit" "1" "$rc"
mv "$EW/cfg.keep" "$EW/wiki.config.json"; mv "$EW/gamma.keep" "$EW/initiatives/gamma.md"
printf -- '---\ntype: initiative\ntitle: q\nassignment_kind: self\nassignment_status: "parked" # quoted\nnext: >-\n  folded next\nwaiting_on: none\n---\nB.\n' > "$EW/initiatives/quoted.md"
printf -- '- [quoted](quoted.md)\n' >> "$EW/initiatives/index.md"
out=$(cd "$EW" && python3 bin/wiki-commit -m "quoted" initiatives/quoted.md initiatives/index.md 2>&1); rc=$?
assert "a quoted status with a comment and a folded next pass" "0" "$rc"
[ "$rc" = 0 ] || printf '%s\n' "$out" | grep -E "INIT|FAIL" | head -5

finish
