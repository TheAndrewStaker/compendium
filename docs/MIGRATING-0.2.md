# Migrating to 0.2: compendium and the work-tracking add-on

> **Update, 2026-12-04: work tracking no longer ships here.** The `compendium-worktrack` add-on
> moved to its own repository and is not part of this marketplace. The work-tracking steps below
> (6, 8-10 and the add-on lines of the others) apply only with that add-on, installed from its
> own repository. Without it, `wiki-migrate apply` removes the old engine's work-tracking files
> (unedited ones only) and the initiative, queue and journal pages stay as ordinary pages.

0.2 does two things at once:

- **Rename.** The plugin and its marketplace were `llm-wiki-plugin@llm-wiki-plugin`. They are now
  `compendium@compendium`, from the repository `TheAndrewStaker/compendium`; GitHub redirects
  the old repository URL. Skills are invoked as `/compendium:<skill>`.
- **Split.** Work tracking moved out of core into the add-on `compendium-worktrack@compendium`.
  Work tracking means initiatives and their schema gate, the generated `STATE.md` board, the
  owner queue, the journal, the log guard, standing aims and the `brief` skill. The add-on has
  no hooks; core runs it through the extension contract (`hooks/ext.py`).

A wiki that never used work tracking only needs the rename (steps 1–7 and 11–13). Its next
`wiki-vendor --install` removes the old engine's work-tracking files.

## What you will see before migrating

Nothing breaks silently. If the new core plugin finds real work-tracking use in a wiki where the
extension is not registered, it says so to you and to the agent at every session start and at
Stop. Real use means an initiative page with `type: initiative`, journal entries, open-asks
items or settings such as `initiative_schema`, `log_guard` or `aims`. Until you migrate:

- The wiki's own vendored engine (the old one) keeps judging commits, both from a terminal and
  from auto-commit, so the initiative gate still holds.
- `wiki-vendor --install` (the core refresh) refuses with exit 3 and names the fix.
  `--force-core-only` overrides it; use that only to drop work tracking on purpose.

## The short way: the migrate skill

After steps 1–7 below (install, configure, remove the old plugin), say "migrate my wiki". The
`migrate` skill runs `wiki-migrate check`, `start`, the work-tracking setup if needed, `apply`
and `verify` on a branch, then shows a PASS/FAIL report: page text identical, every key, value,
date and source kept, lint counters, the commit gate, the OKF export, lint time. You merge the
branch. It works from every earlier engine, including wikis set up before `VENDOR.manifest`
existed. Steps 8–10 below are what it automates.

## Runbook (one machine, one wiki)

1. Check `claude --version`. Record your current `WIKI_ROOT` from `pluginConfigs` in
   `~/.claude/settings.json` (key `llm-wiki-plugin@llm-wiki-plugin`).
2. Before 0.2 reaches you, turn auto-update off for the `llm-wiki-plugin` marketplace (`/plugin`,
   Marketplaces tab).
3. Commit and push the wiki so it is clean.
4. Add the new marketplace and install both plugins:
   ```
   /plugin marketplace add TheAndrewStaker/compendium
   /plugin install compendium@compendium
   /plugin install compendium-worktrack@compendium
   ```
5. Set the wiki root on the new install. Settings are keyed by `plugin@marketplace`, so the old
   value does not carry over:
   `echo '{"WIKI_ROOT":"<path>"}' | claude plugin configure compendium@compendium --values-stdin`.
6. Remove the old install, then reload: `/plugin uninstall llm-wiki-plugin@llm-wiki-plugin`, then
   `/reload-plugins`. `claude plugin list` must show only `compendium` and
   `compendium-worktrack`; if the old plugin is still enabled, every hook runs twice.
7. Start a session. If the wiki uses work tracking, session start says work tracking is not
   running.
8. Say "set up work tracking". The `worktrack-setup` skill runs three steps, each
   reported:
   - `worktrack setup --stage` vendors the extension into `.wiki/ext/worktrack/`, registers it,
     adds `initiatives/` and `open-asks/` to the wiki's folders, and inserts the marked
     `AGENTS.md` and `STATE.md` sections;
   - the core refresh (`wiki-vendor --install`) removes the old engine's copies, keeping any
     file edited in the wiki as `VENDOR-ORPHAN`;
   - `worktrack setup --finish` checks the refresh happened, reports stale instructions and
     commits once.
9. **Moving the settings is optional.** `--finish --migrate-config` moves `initiative_schema`,
   `log_guard`, `aims` and the rest under a `"worktrack"` block (it prints `worktrack: moved <keys> under "worktrack"`). Both
   layouts work. Move them only when **every** machine that commits to this wiki runs 0.2: an
   old install reads only the top-level keys and would stop gating without a word.
10. Prove it works:
    - make a commit and check the board regenerates;
    - `wiki-fm set` an initiative's `next` over its word cap, which must be refused;
    - end a session that logged nothing, and the log guard must speak.
    - convert the frontmatter to OKF v0.3 field names (`timestamp` → `generated`, `reviewed` →
      `verified`, `synthesized_from` → `sources`). Preview, convert, then compare:
      `bash hooks/wiki-python.sh hooks/lint-fix.py --dry-run .` lists the pages;
      `bash hooks/lint.sh` before and after must print the same counters, and `git diff`
      must touch frontmatter only. The old names keep working until you do this.
11. Check the old plugin's data directory under `~/.claude/plugins/data/` for anything worth
    keeping. Only then run `/plugin marketplace remove llm-wiki-plugin`: that deletes the
    directory, and makes rollback slower.
12. **Codex.** Run `codex plugin marketplace add TheAndrewStaker/compendium`, then
    `codex plugin add compendium@compendium` (and `compendium-worktrack@compendium`). Remove the
    old entry and keep `WIKI_ROOT` in the login shell's startup file. Codex runs only the git
    pre-commit gate and CLI steps; there are no session hooks, so auto-commit and session-start
    text do not happen there.
13. Turn auto-update on for the `compendium` marketplace if you want it. It is off by default for
    third-party marketplaces.

## Stale text in your own files

The wiki's `AGENTS.md`, your `CLAUDE.md` files and saved prompts may still name old paths. Find
them with:

```sh
grep -rnE 'llm-wiki-plugin:|hooks/(board|initiative-check|queue-expire|log-guard)\.py|hooks/journal-append\.sh|wiki-fm\S* (caps|backfill-next)' \
  <wiki> ~/.claude/CLAUDE.md
```

`worktrack setup --finish` prints the same report for the wiki. The replacements:

| Old | New |
|---|---|
| `/llm-wiki-plugin:<skill>` | `/compendium:<skill>` (`brief` is `/compendium-worktrack:brief`) |
| `<wiki>/hooks/journal-append.sh` | `<wiki>/.wiki/ext/worktrack/journal-append.sh` |
| `<wiki>/hooks/board.py`, `initiative-check.py`, ... | `<wiki>/.wiki/ext/worktrack/` (run by the hooks; don't call them directly) |
| `wiki-fm caps`, `wiki-fm backfill-next` | `worktrack caps`, `worktrack backfill-next` (the add-on's `bin/worktrack`) |
| `wiki-fm set ... --no-board` | still works; `--no-generate` is the new name |

## What was removed

- The `STATE.md` Inbox soft-cap advisory (`inbox-check.py`, the `inbox_soft_max_*` keys). The
  retired Inbox's tombstone rule is still enforced by the worktrack gate.

## Rollback

1. Disable both new plugins.
2. If the old marketplace was removed (step 11), re-add it pinned to the last single-plugin
   commit (tag `pre-split`), for example with an `extraKnownMarketplaces` entry named
   `llm-wiki-plugin` whose source has `ref: "pre-split"`. Otherwise just pin its `ref`.
3. Reinstall `llm-wiki-plugin@llm-wiki-plugin` and configure `WIKI_ROOT`.
4. Run `/reload-plugins`.
5. `git revert` the wiki's setup commit (and the core refresh, if it was committed separately).
