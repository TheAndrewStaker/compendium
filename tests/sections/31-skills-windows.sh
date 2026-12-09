#!/usr/bin/env bash
# skill text substitution contract, install docs, Windows (Git Bash + python.org Python) portability.
# Sourced setup (tests/lib.sh) gives ROOT, H, Q, CR, pathdir, assert helpers and the commit-1
# fixture wiki in $W; everything else this file uses, it creates.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"

echo "--- skills take the configured root from substitution, not the shell ---"
# Claude Code fills ${user_config.KEY} into skill text; CLAUDE_PLUGIN_OPTION_* reaches hooks only.
for f in "$CORE"/skills/*/SKILL.md; do
  s=$(basename "$(dirname "$f")")
  assert "skill $s never reads the option from the shell" "0" "$(grep -c 'CLAUDE_PLUGIN_OPTION' "$f")"
  if grep -q '\$WIKI_ROOT' "$f"; then
    assert "skill $s names the substituted root" "1" "$(grep -c '\${user_config.WIKI_ROOT}' "$f" | awk '{print ($1>0)}')"
  fi
done
assert_contains "wiki-setup appends to the active config dir's CLAUDE.md" '$CLAUDE_CONFIG_DIR/CLAUDE.md' \
  "$(cat "$CORE/skills/wiki-setup/SKILL.md")"
assert_contains "wiki-setup appends the Codex contract to AGENTS.md" '$CODEX_HOME/AGENTS.md' \
  "$(cat "$CORE/skills/wiki-setup/SKILL.md")"
assert_contains "wiki-setup tells Codex users to export WIKI_ROOT" 'export WIKI_ROOT=' \
  "$(cat "$CORE/skills/wiki-setup/SKILL.md")"
assert "the scaffold ships the AGENTS.md contract" "yes" "$([ -f "$CORE/templates/tree/AGENTS.md" ] && echo yes || echo no)"
assert "the contract never sends agents to the retired STATE.md Inbox" "0" "$(grep -ci 'inbox' "$CORE/templates/tree/AGENTS.md")"
assert_contains "the contract changes work state with wiki-fm" "wiki-fm" "$(cat "$CORE/templates/tree/AGENTS.md")"
# Claude Code reads a project's AGENTS.md (checked 2026-12-09, 2.1.340); the user-level import is
# what reaches sessions in other directories, so Step 6 must not say Claude ignores AGENTS.md.
assert "wiki-setup does not say Claude Code skips AGENTS.md" "0" \
  "$(grep -c 'reads `CLAUDE.md`, not `AGENTS.md`' "$CORE/skills/wiki-setup/SKILL.md")"
assert_contains "wiki-setup says why the user-level import is still needed" 'sessions started in other directories' \
  "$(cat "$CORE/skills/wiki-setup/SKILL.md")"
assert_contains "wiki-setup escapes spaces in the import path" 'escaped as' "$(cat "$CORE/skills/wiki-setup/SKILL.md")"
assert_contains "Claude Code imports the contract rather than copying it" '@<wiki>/AGENTS.md' \
  "$(cat "$CORE/skills/wiki-setup/SKILL.md")"
assert_contains "wrap reports uncommitted pages it did not write" "status --porcelain" \
  "$(cat "$CORE/skills/wrap/SKILL.md")"
assert_contains "wrap is offered when the user signals the session is ending" "signals the session is ending" \
  "$(cat "$CORE/skills/wrap/SKILL.md")"
assert_contains "wrap looks before it files" "Look before you file" "$(cat "$CORE/skills/wrap/SKILL.md")"
assert_contains "and never overwrites a dated record" "Never overwrite a dated record" "$(cat "$CORE/skills/wrap/SKILL.md")"
assert_contains "the contract says to file findings as you go" "File durable findings as pages as you go" \
  "$(cat "$CORE/templates/tree/AGENTS.md")"
assert_contains "and names wrap as the end-of-session sweep" "if the user signals they are finishing" \
  "$(cat "$CORE/templates/tree/AGENTS.md")"
assert_contains "INSTALL.md installs Claude Code from GitHub" "claude plugin marketplace add TheAndrewStaker/compendium" "$(cat "$ROOT/INSTALL.md")"
assert_contains "INSTALL.md installs Codex from GitHub" "codex plugin marketplace add TheAndrewStaker/compendium" "$(cat "$ROOT/INSTALL.md")"
assert_contains "the README points agents at INSTALL.md" "INSTALL.md" "$(cat "$ROOT/README.md")"
assert_contains "the README installs Codex from GitHub" "codex plugin marketplace add TheAndrewStaker/compendium" \
  "$(cat "$ROOT/README.md")"
assert_contains "the README has the user set WIKI_ROOT before setup" "/plugin configure compendium" \
  "$(cat "$ROOT/README.md")"

echo "--- Windows (Git Bash + python.org Python), simulated on this host ---"
WB="$(mktemp -d)"; mkdir -p "$WB/bin" "$WB/w"
REALPY="$(python3 -c 'import sys; print(sys.executable)')"
printf '#!/bin/sh\necho MINGW64_NT-10.0\n' > "$WB/bin/uname"
printf '#!/bin/sh\necho "store stub" >&2; exit 9009\n' > "$WB/bin/python3"
printf '#!/bin/sh\n"%s" "$@" | sed "s/$/\r/"\nexit 0\n' "$REALPY" > "$WB/bin/python"
chmod +x "$WB/bin/"*
out=$(printf 'from stdin' | PATH="$(pathdir "$WB/bin"):$PATH" "$CORE/hooks/wiki-python.sh" -c 'import sys; print(sys.argv[1] + "|" + sys.stdin.read())' "a b")
assert "the launcher skips the Store stub and passes args and stdin" "a b|from stdin" "$out"
assert "and strips CRLF from Windows Python output" "0" "$(printf '%s' "$out" | grep -c "$CR")"
printf '#!/bin/sh\n"%s" "$@"\n' "$REALPY" > "$WB/bin/python"; chmod +x "$WB/bin/python"
PATH="$(pathdir "$WB/bin"):$PATH" "$CORE/hooks/wiki-python.sh" -c 'import sys; sys.exit(7)'; rc=$?
assert "and keeps the interpreter's exit status" "7" "$rc"
assert "wiki-fm compares wiki paths with forward slashes" "1" \
  "$(grep -c 'relpath(.*).replace(os.sep, "/")' "$CORE/bin/wiki-fm" | awk '{print ($1>0)}')"
assert "session-status reads hook input without select()" "0" "$(grep -c 'select' "$CORE/hooks/session-status.sh")"
python3 "$CORE/bin/wiki-scaffold" "$WB/w/fresh" >/dev/null
assert "a scaffolded wiki pins LF line endings" "yes" "$([ -f "$WB/w/fresh/.gitattributes" ] && echo yes || echo no)"
git -C "$WB/w/fresh" init -q; git -C "$WB/w/fresh" add -A
git -C "$WB/w/fresh" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit -qm s
git -c core.autocrlf=true clone -q "$WB/w/fresh" "$WB/w/clone"
assert "a CRLF-configured clone still checks out the gate with LF" "0" "$(grep -c "$CR" "$WB/w/clone/hooks/pre-commit")"
assert "hooks.json registers no per-tool-call hook" "0" "$(grep -c 'PostToolUse' "$CORE/hooks/hooks.json")"
rm -rf "$WB"

echo "--- setup asks the same fixed questions every run; the template carries the rules ---"
S="$CORE/skills/wiki-setup/SKILL.md"
assert_contains "setup asks the name in fixed words" '"What should I call you in the wiki?"' "$(cat "$S")"
assert_contains "the tools question is one multi-select" '"Which of your tools should know about the wiki?"' "$(cat "$S")"
assert_contains "the backup question is fixed, local-only by default" '"No, this computer only (Default)"' "$(cat "$S")"
assert_contains "the backup question warns about where work notes may go" "Work notes belong somewhere your employer approves" "$(cat "$S")"
assert_contains "git is not a question" "Git is not optional" "$(cat "$S")"
assert_contains "setup never creates a repo or picks a host" "Never create a repository or choose a host" "$(cat "$S")"
assert_contains "writing style is not asked" "Do not ask about writing style" "$(cat "$S")"
assert_contains "the source inbox is not asked" "or a source inbox" "$(cat "$S")"
assert_contains "the agent hand-edits nothing after scaffolding" "Edit nothing else by hand." "$(cat "$S")"
assert_contains "topology defaults to single-wiki in the template config" '"topology": "single-wiki"' "$(cat "$CORE/templates/tree/wiki.config.json")"
assert_contains "the template config keeps auto_push off" '"auto_push": false' "$(cat "$CORE/templates/tree/wiki.config.json")"
SW=$(mktemp -d)
bash "$CORE/hooks/wiki-python.sh" "$CORE/bin/wiki-scaffold" "$SW/w" --owner "  Sam   Q " >/dev/null 2>&1
assert_contains "wiki-scaffold --owner writes the name" "- **Owner:** Sam Q" "$(cat "$SW/w/KNOWLEDGE.md")"
assert "the scaffolded KNOWLEDGE.md has no placeholders left but writing preferences" "1" \
  "$(sed -n '/^## Local configuration/,$p' "$SW/w/KNOWLEDGE.md" | grep -c '<[a-z ]*>')"
bash "$CORE/hooks/wiki-python.sh" "$CORE/bin/wiki-scaffold" "$SW/w2" --owner >/dev/null 2>&1; rc=$?
assert "--owner with no name is refused" "2" "$rc"
rm -rf "$SW"
assert_contains "the first probe never reports a red failure" "probe so that every command exits 0" "$(cat "$S")"
assert_contains "the contract carries the reread-cold rule" "Write pages to be reread cold." "$(cat "$CORE/templates/tree/AGENTS.md")"
assert_contains "the contract says only stage-source writes sources/" "nothing
  else writes to \`sources/\`" "$(cat "$CORE/templates/tree/AGENTS.md")"
assert_contains "KNOWLEDGE.md has an Owner line, not a voice choice" "- **Owner:** <your name>" "$(cat "$CORE/templates/tree/KNOWLEDGE.md")"
assert "meeting-notes no longer transcribes" "0" "$(grep -c 'transcribe-media\|mlx_whisper' "$CORE/skills/meeting-notes/SKILL.md")"
assert_contains "meeting-notes searches the configured inbox" "source_inbox" "$(cat "$CORE/skills/meeting-notes/SKILL.md")"
assert_contains "the template ignores sources-media/" "/sources-media/" "$(cat "$CORE/templates/tree/gitignore")"

finish
