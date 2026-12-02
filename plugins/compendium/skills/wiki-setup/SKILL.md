---
name: wiki-setup
description: >-
  One-time scaffolding of a knowledge wiki after installing the plugin: create the wiki
  directory from templates, install the deterministic lint gate, and (with confirmation)
  git-init, wire the agent contract (AGENTS.md) into Claude Code and Codex, and configure Obsidian. Consent-first and
  entry-path aware — never annexes an existing config directory. Use right after installing
  the plugin, or when the user says "set up the wiki", "initialize my wiki", "scaffold a wiki".
---

# wiki-setup: scaffold a wiki (consent-first)

Turn a fresh install into a working wiki. **Every mutation of pre-existing state is an OFFER, not a
default** — this skill must be safe to run against a directory that already holds the user's files.

## Step 1 — Resolve and confirm the wiki root
- The configured root is `${user_config.WIKI_ROOT}`. If that is empty or still reads as a placeholder (no root configured,
  or a harness that does not fill it in), use `$WIKI_ROOT`, else `~/wiki`. Expand a leading `~`. The shell does
  not carry the configured value: write the path itself into every command. Run Python scripts through `hooks/wiki-python.sh` exactly as written below, never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows (where `python3` may be the Microsoft Store stub).
- **Check for an existing wiki in four places only, never a search:** the configured root above,
  `$WIKI_ROOT`, `~/wiki`, and any path in the `llm-wiki:begin` block of `~/.claude/CLAUDE.md` or
  `~/.codex/AGENTS.md`. A place counts as a wiki only if it has `KNOWLEDGE.md` and is not inside the
  plugin's own folder (`${CLAUDE_PLUGIN_ROOT}`) or the plugin cache. Never pick one yourself; tell the user:
  > I checked four places for an existing wiki: the plugin's configured root (`<A>`), `$WIKI_ROOT`,
  > `~/wiki`, and the path your CLAUDE.md points to. I did not look anywhere else.
  > Found: `<B>` (a wiki, last commit `<date>`). The plugin is set to `<A>`, which is not a wiki.
  > I recommend `<B>`. Using it changes nothing inside it: the plugin setting points at it, and from the
  > next session on, session start reads from it and auto-commit saves to it. Or name another path, or
  > say "new" to create one at `~/wiki`.

  With nothing found: "No existing wiki in the four places I checked. I will create one at `~/wiki`: a new
  folder; nothing existing is touched. OK?"
- **When the chosen root differs from the configured one**, the hooks would keep looking at the old one
  (they read only the plugin option). With the user's OK, set it and tell them to restart Claude Code:
  `echo '{"WIKI_ROOT":"<path>"}' | claude plugin configure compendium@compendium --values-stdin`
  (they can also use `/plugin configure compendium`).
- **In Codex** there is no plugin option: the root comes from `$WIKI_ROOT` in the user's shell. If it is unset
  or differs from the path the user wants, tell them to add `export WIKI_ROOT="<path>"` to the shell startup
  file their login shell reads, so later sessions find the same wiki.
- **State the resolved path and confirm it** before writing anything.
- **Refuse a tool's config folder by default:** a folder named `.claude` or `.codex`, or one holding
  `settings.json` next to `projects/` or `plugins/`, is an agent's configuration, not a wiki home (a wrong
  install answer can point the root there). Say so and propose `~/wiki`. Only if the user insists on
  `~/.claude` (the power-user layout), warn: "this shares your Claude Code config dir; git-init here will
  track your personal config unless we use an allowlist gitignore", and use the allowlist variant noted in
  the template `gitignore`.

## Step 2 — Detect the entry situation
- **Fresh** (dir missing or empty) → greenfield: proceed through all steps.
- **Populated, but the user never chose it** (the configured root has files and no `KNOWLEDGE.md`, and the
  user did not name it in conversation) → it is almost certainly a wrong install answer, such as the folder
  Claude Code started in. Do not offer to add a wiki there. Say: "The plugin's wiki root is `<root>`, which
  holds other files and is not a wiki. I recommend a folder of its own at `~/wiki`." Then follow Step 1's
  setting step for `~/wiki` (or the path they name).
- **Populated, and the user chose it** (dir has unrelated files, and Step 1 did not refuse it) → ADOPT: create-only. Never
  overwrite an existing file; list what you would add and confirm before each git/CLAUDE.md action.
- **Already a wiki** (has `KNOWLEDGE.md`) → this is a re-run: only fill gaps, idempotently.

## Step 3 — Scaffold the tree (create-only)
Run `bash "${CLAUDE_PLUGIN_ROOT}/hooks/wiki-python.sh" "${CLAUDE_PLUGIN_ROOT}/bin/wiki-scaffold" <wiki>`. It copies `templates/tree/` into the wiki
root, **skipping any file that already exists**, renames the template `gitignore` to `.gitignore`, stamps
`timestamp:` in the `KNOWLEDGE.md`/`STATE.md`/`ROADMAP.md` it created to today (so a fresh wiki isn't born
stale), and performs Step 4. Show the user its `created` lines. Then fill the KNOWLEDGE.md "Local configuration" section by asking
the user the few questions there (name/voice, **knowledge routing/topology**, source inbox, corroboration
sources, review gates). Topology matters most: default to `hub-and-spokes` for anyone working in shared
code repos (team-audience knowledge goes to the team's own repos as reviewed docs; this wiki keeps the
private view + pointers), `single-wiki` for solo use. Record the answer — it is what stops future
sessions from re-deriving where facts belong.
Write the selected value to both the prose declaration and `wiki.config.json`'s `topology` key.
Set `auto_commit: false` for a `shared-wiki` unless its maintainers explicitly accept direct automated
commits. Keep `auto_push: false` unless the user explicitly opts into network writes.

## Step 4 — Install the wiki's own lint + search scripts
`wiki-scaffold` already ran `bash "${CLAUDE_PLUGIN_ROOT}/hooks/wiki-python.sh" "${CLAUDE_PLUGIN_ROOT}/bin/wiki-vendor" --install <wiki>`. It copies the deterministic
engine into `<wiki>/hooks/` and the CLIs into `<wiki>/bin/`, and writes `hooks/VENDOR.manifest`
recording the plugin version and a hash per file. This makes the wiki self-contained: a bare clone
lints AND searches with no plugin installed.

Do not hand-list the files. The set is derived by `wiki-vendor` from the plugin tree, because a list
maintained in prose here goes stale the first time a hook is added, and a wiki missing one checker
reports `?` for its counter rather than failing. `vendor-check.py` reports a missing, modified or
out-of-date copy on every lint, and `lint.sh` refuses to run at all if a checker it calls is absent.

Always invoke search as `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-query" <terms>`, never bare `wiki-query` or
`python3 .../wiki-query`: the `#!/usr/bin/env python3` shebang is not exec-able on every host (some Python
launchers cannot be run through `env`), and on Windows `python3` may be the Microsoft Store stub. The
launcher picks a real Python 3 on every platform, which is how the hooks call it too.

To refresh after a plugin update, re-run the same command. If it refuses (exit 3), it prints why
and what to run first, typically an add-on's setup for features the wiki's old engine carried;
follow that message, and use `--force-core-only` only when the user decides to drop the feature.
A `VENDOR-ORPHAN` line names an engine file that was edited locally and kept: show it to the user.

## Step 5 — OFFER git + the gate (confirm)
Offer, don't assume: `git init` (if not already a repo), `git config core.hooksPath hooks`, and make the
initial commit yourself (`git add -A && git commit`), showing the user exactly what is in it first. If the
user declines the gate, the wiki still works; lint is just manual.

## Step 6 — OFFER to wire the agent contract (confirm, idempotent)
This is what makes the wiki non-inert: without it, no session knows to consult the wiki. The contract is
one file, `<wiki>/AGENTS.md` (scaffolded in Step 3). The user's harness instructions point at it; they do
not hold their own copy. Offer, for each harness the user runs, a block between the lines
`<!-- llm-wiki:begin -->` and `<!-- llm-wiki:end -->`:

- **Claude Code** reads `CLAUDE.md`, not `AGENTS.md`, and follows `@` imports. In
  `$CLAUDE_CONFIG_DIR/CLAUDE.md` (else `~/.claude/CLAUDE.md`) the block is one line: `@<wiki>/AGENTS.md`, with each space in the path escaped as `\ ` (an unescaped
  space silently breaks the import).
- **Codex** reads `AGENTS.md` and has no import. In `$CODEX_HOME/AGENTS.md` (else `~/.codex/AGENTS.md`) the
  block is the body of `<wiki>/AGENTS.md`, under a first line naming the wiki path, and is a generated copy:
  say that re-running `wiki-setup` refreshes it after the contract changes.

Write only between the markers: create the file if it is missing, replace an existing block, never touch
anything outside it.

## Step 7 — OFFER Obsidian config (confirm)
If the user uses Obsidian: offer to set `.obsidian/app.json` so "Use [[Wikilinks]]" is OFF and new links are
relative-path (load-bearing for cross-tool clickability). Optional; blocks nothing.

## Step 8 — Report + the auto-commit ceremony line
Summarize what was created. State plainly: **"From now on, changes under your wiki auto-commit at the end of
each turn"** (via the plugin's Stop hook), how to see them (`git -C <wiki> log`), and how to turn it off
(disable the plugin to stop the hooks; `git -C <wiki> config --unset core.hooksPath` to drop the lint gate).
In Codex the auto-commit hook stands down: say instead that changes are committed when the agent runs
`wiki-commit` (the contract tells it to) or the `wrap` skill.
If the user opted into `auto_push` and a content remote exists, note that commits also push.
Then point the user at `wiki-init` if they have existing docs to migrate.
