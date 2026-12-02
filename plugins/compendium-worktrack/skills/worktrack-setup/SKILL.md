---
name: worktrack-setup
description: >-
  Set up, refresh or check work tracking (initiatives, the generated STATE board, the owner queue,
  the journal, the log guard) in an existing knowledge wiki. Use after installing the work-tracking
  add-on, when session start says work tracking is not running for this wiki, when `worktrack
  status` reports the payload behind, or when the user says "set up work tracking" or
  /worktrack-setup.
---

# Work tracking setup

The add-on registers no hooks. It vendors its extension into the wiki (`<wiki>/.wiki/ext/worktrack/`)
and lists it under `"extensions"` in `wiki.config.json`; the core plugin's hooks run it from there.
Setup is staged around a refresh of the core engine, so a wiki is never left with neither the old
engine's work tracking nor the new extension.

**Wiki root.** Use the path session start printed as `wiki root:`; else `$WIKI_ROOT`; else `~/wiki`.
Write it into every command below as `<wiki>`. `WT` below stands for
`bash "${CLAUDE_PLUGIN_ROOT}/hooks/wiki-python.sh" "${CLAUDE_PLUGIN_ROOT}/bin/worktrack"`.

## Steps

1. **Check.** `WT status --root "<wiki>"`. `WORKTRACK current` means nothing to do: say so and stop.
   No `KNOWLEDGE.md` in `<wiki>`: the wiki is not set up; run the core `wiki-setup` skill first.
2. **Stage.** `WT setup --stage --root "<wiki>"`. It copies the payload, registers it, adds
   `initiatives/` and `open-asks/` to the content folders, un-ignores `.wiki/` if the wiki's
   `.gitignore` would hide it, and writes its marked sections into `AGENTS.md` and `STATE.md`.
   Re-running it is safe.
3. **Refresh core.** Run the core plugin's refresh exactly as its `wiki-setup` skill's refresh path
   says (it ends in `wiki-vendor --install "<wiki>"`). That replaces the wiki's engine and removes the
   old engine's copies of the work-tracking scripts. A `VENDOR-ORPHAN` line names a file it kept
   because it was edited locally: show it to the user.
4. **Finish.** Ask the user once whether to move the old top-level settings (`initiative_schema`,
   `log_guard`, `aims`, ...) under a `"worktrack"` block in `wiki.config.json`; both layouts work.
   Recommend it only when every machine that commits to this wiki already runs the new plugins:
   an old install reads only the top-level keys and would silently stop gating. Then
   `WT setup --finish --root "<wiki>"` (add `--migrate-config` if they said yes). It prints every
   `STALE-TEXT` line in `AGENTS.md`, `KNOWLEDGE.md`, `CLAUDE.md` and `~/.claude/CLAUDE.md` that still
   names an old path, then commits the setup in one commit.
5. **Stale text.** For each `STALE-TEXT` line, propose the replacement (the old `hooks/journal-append.sh`
   is now `.wiki/ext/worktrack/journal-append.sh`; `wiki-fm caps` and `backfill-next` are
   `worktrack caps` / `worktrack backfill-next`; the `llm-wiki-plugin:` skill prefix is `compendium:`)
   and apply what the user confirms. Never edit `~/.claude/CLAUDE.md` without that confirmation.
6. **Verify.** `WT status --root "<wiki>"` prints `WORKTRACK current`, and
   `bash "<wiki>/hooks/lint.sh" "<wiki>"` ends in OK. Report both.
