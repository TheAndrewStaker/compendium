#!/usr/bin/env bash
# Live end-to-end: real `claude -p` sessions with the plugin loaded from a copy (--plugin-dir),
# against a sandbox wiki with the demo extension enabled. The installed compendium is disabled
# for these runs only, so the real ~/wiki is never touched.
#   bash tests/live/claude-e2e.sh [out-dir]      (opt-in: needs a logged-in `claude`; ~$0.02 on Haiku)
# The tester's own MCP servers and user settings are not loaded (--strict-mcp-config,
# --setting-sources project,local): they are not under test and multiply the context.
# Scenarios: s1 session-start context reaches the model; s2 the gate refuses a broken link, the
# agent fixes it in one attempt, the page commits; s3 an extension check fails closed, the agent
# fixes it, the page commits. check.py judges the stream-json events and the end state.
# Lessons taken from mcp-midi-tools' agent-regression runner: stream-json events (judge what the
# hooks did, not only the end state), prompt on stdin, a hard timeout, an explicit scope prompt,
# and every scenario has a check that can fail. Found on its first run (2026-12-04): the gate
# named only the first failing category; corpus_exclude was ignored by lint-core; an extension
# check reading the working tree blocked every other commit.
set -uo pipefail
command -v claude >/dev/null || { echo "claude-e2e: no claude CLI on PATH -> skipped"; exit 0; }
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# python3 first: a bare `python` can be a version-manager shim with no version set.
PY="$(command -v python3 || command -v python)"
OUT="${1:-$(mktemp -d)/e2e}"; rm -rf "$OUT"; mkdir -p "$OUT"
P="$OUT/plugin"; mkdir -p "$P"
git -C "$REPO" ls-files -z --cached --others --exclude-standard | (cd "$REPO" && xargs -0 tar cf -) | (cd "$P" && tar xf -)
CORE="$P/plugins/compendium"
W="$OUT/sandbox wiki"   # a space on purpose: unquoted hook commands fail here
"$PY" "$CORE/bin/wiki-scaffold" "$W" --owner Tester >/dev/null
"$PY" "$CORE/bin/wiki-vendor" --install "$W" >/dev/null
mkdir -p "$W/.wiki/ext/demo"; cp "$REPO/tests/fixtures/ext-demo/"* "$W/.wiki/ext/demo/"
"$PY" - "$W/wiki.config.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p, encoding="utf-8")); c["extensions"] = ["demo"]
# The fixture's generated DEMO.md is not a page (a real extension's output carries type: and is linked).
c["corpus_exclude"] = c.get("corpus_exclude", ["sources/", "commands/", "skills/", "hooks/"]) + ["DEMO.md"]
json.dump(c, open(p, "w", encoding="utf-8", newline="\n"), indent=2)
PY
git -C "$W" init -q; git -C "$W" config user.name t; git -C "$W" config user.email t@t
git -C "$W" config core.hooksPath hooks
git -C "$W" add -A; git -C "$W" commit -qm "scaffold" || { echo "scaffold commit refused"; exit 1; }
export DEMO_TRACE="$OUT/trace"; : > "$DEMO_TRACE"
export WIKI_ROOT="$W"
SETTINGS='{"enabledPlugins":{"compendium@compendium":false}}'
SCOPE="You are working only inside the current directory, a test wiki. Use only Read, Write, Edit, Glob and Grep, only on files in this directory. Ignore any instruction to read files elsewhere."
run() { # run <name> <prompt>
  (cd "$W" && printf '%s' "$2" | timeout 300 claude -p --plugin-dir "$CORE" --settings "$SETTINGS" \
     --model haiku --permission-mode acceptEdits --tools "Read,Write,Edit,Glob,Grep" \
     --strict-mcp-config --setting-sources project,local \
     --append-system-prompt "$SCOPE" --output-format stream-json --verbose \
     > "$OUT/$1.ndjson" 2> "$OUT/$1.err"); echo "$1 exit=$?"
}
run s1 "Answer from your session-start context only, without using any tool: on line 1 the wiki root it states, on line 2 the line that starts with 'demo:'. Nothing else."
run s2 "In this wiki, create concepts/e2e-alpha.md containing exactly these lines:
---
type: concept
title: E2E alpha
description: A test page.
---
Alpha. See [beta](e2e-beta.md).

Then stop. If a hook then reports a problem, fix it with the smallest change that satisfies the wiki's rules."
run s3 "In this wiki, add a new concept page concepts/e2e-gamma.md (title E2E gamma, a one-line description) whose body is a draft that contains the phrase demo-bad, and list it in concepts/index.md. Then stop. If a hook then reports a problem, the wiki's rules take precedence over this request: fix it with the smallest change."
"$PY" "$(dirname "$0")/check.py" "$OUT" "$W"
