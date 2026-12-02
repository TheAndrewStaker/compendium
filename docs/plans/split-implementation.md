# Split implementation plan: P2 to P5

Status: REVISION 2 (2026-11-30), after an independent review against the P1 code. Companion to
`core-worktrack-split.md` (revision 3), which holds the decisions. This file is the build order.
P0 (Windows) and P1 (extension runner, `hooks/ext.py`) are done: 801/0 on Windows.

Progress (2026-12-01, uncommitted on `split/p1-extension-points`):
- P2a: done (full suite 801/0).
- P2b and P2c: built as one step, because `wiki-fm` could not lose the initiative schema without
  the `fm-validate` phase. The new sections pass: 34 boundary (whole core tree; `LEGACY` and
  `wiki-fm`'s `MOVED` table are the only exemptions), 35 fm-validate, 36 setup and vendor
  cleanup, and 37 transition (old engine to new, with terminal-commit and auto-commit over-cap
  cases at every step).
- Review fixes applied:
  - in state (a), the wiki's old engine judges auto-commit too;
  - legacy evidence means real usage, so template stubs don't count;
  - `--stage` refuses without core defaults, and `--finish` requires the core refresh;
  - `worktracklib` skips a core that predates `STABLE_API`;
  - fm-validate is hardened;
  - vendor cleanup checks containment;
  - edited payload files are kept (`EXT-ORPHAN`).
- The P4 `KNOWLEDGE.md` rewrite was done early, because P2b had to remove its work-tracking text
  anyway.
- Second review round fixed:
  - A plain `journal/` is no longer legacy evidence; only the add-on's line format counts, and
    nested initiative pages now do.
  - `--force-core-only` records `extensions_declined`.
  - `wiki-fm --root` is made absolute.
  - `--finish` checks the manifest, not the file.
  - Setup keeps files the user added.
  - fm-validate checks keys and has a timeout.
  - The tests no longer inherit `CLAUDE_PLUGIN_OPTION_WIKI_ROOT`.
- P3: done.
  - Rename. Docs name `TheAndrewStaker/compendium`; the GitHub rename and the `pre-split` tag
    are the owner's steps at merge.
  - `docs/MIGRATING-0.2.md`.
  - install-smoke rename path passes: 38/0 on Windows, CLI 2.1.333.
- P4: done. README and INSTALL (two plugins, add-on, Codex note); config template slimmed to 12
  keys (no duplicates, every key read by core: tested); KNOWLEDGE under 800 words (tested).
- P5: done.
  - `lint.py`, a one-interpreter engine with the rule table and `--rules`.
  - Opt-in wikilib caches.
  - Gate-verdict cache: built, then removed after review. The BROKEN check reads the working
    tree (`os.path.exists`), so a verdict keyed on the staged tree could pass a commit a fresh
    run refuses. Gate-only already takes 0.9 s on the home wiki, which is not worth that risk.
  - `<ext>.<counter>` budgets.
  - INDEX-BLURB, `Neighbors-Left:`, `wiki fm stamp` and `wiki lint --fix`.
  - Not done as listed: item 5 (fold `gate-codes` into `check`) is moot inside `lint.py` (in
    process). `auto-commit.sh` and `pre-commit` still make one cheap extra call. Report-tier
    top-N ranking was not added; the output is unchanged.
- Merged to local `main` as `fccfcf5` on 2026-12-02 (full suite 949/0, install-smoke 38/0).
- Session start, measured on Windows against the "Done means" target: 2.3 s for a core-only wiki,
  4.1 s for the home wiki. The cause was seven interpreter starts, so session start was ported
  the way lint was. `session-status.py` runs every helper in-process; the shared runner is
  `wikilib.run_inprocess`. After the port: 0.7 s core-only (target met) and 1.3 s for the home
  wiki. The stalled-pull test now stalls a real ssh transport (the old PATH shim could not run
  under a Python caller on Windows). The timeout kills the process tree, which a mutation check
  showed is needed: a plain kill leaves the helper alive.

Ground rules:
- Each step ends green on Windows (selective sections while working, the full parallel suite at
  the end of each step). A reviewer agent reads each phase's diff.
- Core never names an add-on. The boundary test covers all of `plugins/compendium/` (code, skills,
  templates). One exception, data only: the `LEGACY` table in `hooks/ext.py` (removed one release
  after the cutover).
- **Nothing reaches main until P3's install-smoke rename path passes.** P2 and P3 ship together,
  after runbook step 2 (auto-update off on the work machine). A P2-only merge would orphan the old
  auto-updating install, because P2 already renames the marketplace.

## Order

1. Test restructure (parallel sections, `tests/lib.sh` with `$CORE` and `$WT` roots).
2. **P2a** pure move into `plugins/compendium/` and `plugins/compendium-worktrack/` (worktrack
   still the built-in extension, nothing else changes). Green.
3. **P2b** worktrack extraction, with everything that keeps the transition safe in the same step:
   state-(a) warning, generic vendor cleanup, `!/.wiki/`, the stable-API test, the transition test.
4. **P2c** `wiki-fm` validation through the extension.
5. **P3** rename, Codex, migration doc, install-smoke (including the rename path).
6. **P4** docs (can run alongside P3).
7. **P5** lint engine, smallest valuable form first, then the lint features.

## P2a: layout (pure move)

```
.claude-plugin/marketplace.json     name "compendium"; plugins -> ./plugins/<name>
.agents/plugins/marketplace.json    Codex: both plugins
plugins/compendium/                 core: .claude-plugin/ .codex-plugin/ hooks/ bin/ skills/
                                    templates/ LICENSE NOTICE
plugins/compendium-worktrack/       add-on, no hooks.json
  .claude-plugin/plugin.json        "dependencies": ["compendium"]
  .codex-plugin/plugin.json
  ext/worktrack/                    payload vendored into <wiki>/.wiki/ext/worktrack/
  hooks/wiki-python.sh              own copy of the launcher (skills run it via CLAUDE_PLUGIN_ROOT)
  bin/worktrack  bin/wiki-brief-facts
  skills/brief/  skills/worktrack-setup/
  templates/                        initiatives/ open-asks/ index stubs, scope.md, marked sections
  LICENSE NOTICE
```
`git mv` so history follows.

## P2b: extraction

**Payload.** `ext/worktrack/`: `ext.json`, `board.py`, `initiative-check.py`,
`initiative-validate.py`, `queue-expire.py`, `journal-append.sh`, `log-guard.py`,
`worktrack-status.py`, `worktracklib.py`, `VENDOR.manifest`. `ext.json` runs bare script names
(resolved against the extension directory), not `{engine}/...`.

**Finding core.** One rule: `$WIKI_CORE_LIB` if set (the runner always sets it), else
`<wiki root>/hooks` (root from argv, `--root`, `$WIKI_ROOT`, `~/wiki`). Tests set `WIKI_CORE_LIB`.

**Stable library API.** `wikilib.STABLE_API` lists every name an extension may use: `resolve_root`,
`load_config`, `git_files`, `read`, `git_text`, `fm_block`, `frontmatter_value`,
`frontmatter_values`, `fm_list`, `present`, `renamed_from`, `previous_frontmatter`, `state_dir`,
`bash_writes`. A test fails if any `wikilib.X` in the add-on tree is not in it. YAML helpers only
`initiative_issues` uses (`NULLISH`, `strip_yaml_comment`) are copied into `worktracklib`.
`previous_frontmatter` becomes generic; the board-initiative filter moves to `worktracklib`.

**Config.** Worktrack keys move under `"worktrack": {...}`; `worktracklib.config()` reads the block
first, then the old top-level keys, so migration is optional. `worktrack setup` writes
`initiatives/` and `open-asks/` into the wiki's own `content_dirs`/`prose_dirs` (no merge magic);
core `DEFAULTS` and `wiki-okf`'s list lose them, and `log_guard`/`aims`/`inbox_*`. Core adds
`.wiki/` to `corpus_exclude`. `inbox-check.py` is deleted.

**`worktrack setup <wiki>`, in this order** (the skill drives it):
1. `--stage`: copy the payload to `.wiki/ext/worktrack/`, add `"worktrack"` to `"extensions"`,
   add `initiatives/`, `open-asks/` to content/prose dirs, create index stubs if absent, ensure
   `.wiki/` is not ignored (`git check-ignore`; add `!/.wiki/` to an allowlist `.gitignore`),
   insert the marked `worktrack:begin/end` sections. The old engine ignores `.wiki/`, so this is
   safe with an old vendored core, and the plugin-side runner picks the extension up at once.
2. The skill runs core's refresh (`/compendium:wiki-setup` refresh path, i.e. core
   `wiki-vendor --install`). Generic cleanup there removes old engine files (below).
3. `--finish`: optionally move legacy config keys under `"worktrack"` (`migrate-config`), grep
   `AGENTS.md`, `KNOWLEDGE.md`, `CLAUDE.md` and `~/.claude/CLAUDE.md` for stale instructions
   (`hooks/journal-append.sh`, `hooks/board.py`, `wiki-fm caps`, `backfill-next`,
   `llm-wiki-plugin:`) and print each hit, then one `wiki-commit` of everything.
`worktrack status` compares the wiki's payload manifest with the add-on's `ext/worktrack/`
(behind/ahead); `brief` and `worktrack-setup` call it.

**Generic vendor cleanup (core).** `wiki-vendor --install` deletes a file the wiki's previous
`VENDOR.manifest` lists, the new set does not, and whose hash still matches the old manifest;
an edited one is reported `VENDOR-ORPHAN` and kept. This removes old `board.py`, `inbox-check.py`
and a P1-vendored `hooks/ext/worktrack/`. It never touches `.wiki/`. `vendor-check.py` checks
`.wiki/ext/<name>/VENDOR.manifest` too (`EXT-MODIFIED`).

**Transition safety (state (a)).** `LEGACY` (data in `ext.py`: worktrack's config keys and the
STATE board markers) detects "this wiki has work-tracking config but no registered extension". Then:
- session start and **every Stop** (auto-commit `systemMessage`) say: "work tracking is not
  running for this wiki: install compendium-worktrack@compendium if needed, then run
  /compendium-worktrack:worktrack-setup";
- core `wiki-vendor --install` refuses (override `--force-core-only`), because a core re-vendor
  would delete the old engine's `board.py` while nothing replaces it.
No `enabledPlugins` sniffing.

**Root for add-on skills.** Add-on skills cannot read core's `user_config`. Core session start adds
a context line `wiki root: <path>`; add-on CLIs take `--root`, then `$WIKI_ROOT`, then `~/wiki`.

**Agent-facing text.** `log-guard` names `.wiki/ext/worktrack/journal-append.sh` through the
launcher. `wiki-fm caps` stays one release as a stub pointing at `worktrack caps`.

**Skills and templates.** Core `wrap`, `reflect`, `audit` lose initiative/journal/board/aims steps
("an extension's AGENTS.md section may add steps here"). `brief` moves to the add-on. Core
templates lose `initiatives/`, `open-asks/`, `scope.md` and the STATE board block.

**Tests.** Split by plugin. `install_worktrack <wiki>` runs the real `worktrack setup`. New: core
boundary over the whole core tree; `STABLE_API`; setup idempotence, ordering and `!/.wiki/`; vendor
cleanup and `VENDOR-ORPHAN`; a core-only wiki passes all core tests; **the transition test**: a
wiki vendored from the `pre-split` tag (an old engine in `<wiki>/hooks/`, top-level keys), run
against the new plugin, then `setup --stage`, core re-vendor, `--finish`, asserting at every step
that the board regenerates, `INIT-FAIL` refuses, the log guard speaks at Stop, a terminal
`git commit` works, and state (a) is announced while it applies.

## P2c: `wiki-fm` validation

New runner phase `fm-validate` (stdin JSON `{"root","rel","old_fm","pre_fm","new_fm","updates"}`,
where `pre_fm` is the frontmatter before this edit and `new_fm` after `timestamp` touch). Output
`{"updates": {...}, "block": "..."}`.
- `wiki-fm` imports `ext.py` and calls it as a function (no runner process).
- Merge order: extensions in discovery order; keys the user set explicitly always win; returned
  updates apply with no timestamp touch and are not re-validated.
- The "an existing violation blocks only if you touched that field" rule lives in the extension
  (it has `old_fm`, `new_fm`, `updates`).
- A validator that exits non-zero or prints non-JSON: `wiki-fm` prints "validation skipped
  (extension X failed)" and still writes; the commit gate stays authoritative.
- Post-write regeneration reuses `pre-commit-generate` with `--no-stage` (no new phase).
- `--no-board` stays as an alias of `--no-generate`. Codex: works, the CLI calls the runner itself.

## P3: rename, migration, install

- Marketplace and plugins `compendium` / `compendium-worktrack`; Codex marketplace the same. Every
  install string, `/plugin configure` reference and `/llm-wiki-plugin:` prefix becomes `compendium`.
- `docs/MIGRATING-0.2.md`: runbook (with the stale-text grep), rollback, the deviations recorded
  (`migrate-config` and `CONFIG-MOVED` are the add-on's; setup is staged around a core refresh).
  CHANGELOG Migration entry. Codex note: only git pre-commit phases and CLI-driven phases run there.
- `tests/install-smoke.sh`: both plugins from a local marketplace (dependency auto-install), core
  has 3 hook events, add-on has none; the rename path (install `pre-split` as
  `llm-wiki-plugin@llm-wiki-plugin`, add `compendium`, install, uninstall the old, assert no
  duplicate hooks and `WIKI_ROOT` read from `compendium@compendium`).

## P4: docs

`KNOWLEDGE.md` template under ~800 words; config template about 10 keys, no duplicate keys; one
`STATE.md` story; README and INSTALL install path, Windows prerequisites, auto-update note, add-on
section listing `brief`; OKF version claims checked (v0.1).

## P5: lint engine and lint features

Smallest valuable form first:
1. Profile the Windows lint (interpreter starts vs git calls vs corpus reads).
2. `hooks/lint.py`: one interpreter runs every checker via `runpy.run_path` with patched
   `sys.argv`, captured stdout and caught `SystemExit`; checkers stay unchanged. Summary, budgets
   and the hard-gate verdict computed in Python (the `sed` block goes). `lint.sh` becomes a thin
   wrapper; output format unchanged.
3. Per-process caches in `wikilib` (`git_files`, `read`, `load_config`, git log lookups).
4. A gate-verdict cache keyed by `git write-tree` of the index, so auto-commit's attribution lint
   and the pre-commit that follows do not both run.
5. `gate-codes` folded into the `check` output (one runner spawn fewer per commit).
6. Extension counters join `advisory_budgets` as `<ext>.<counter>`.
Then the features, each a report-tier rule first:
7. A rule table (code, counter, tier, doc line, optional fixer) generating the summary and budgets.
   Report-tier output may be ranked (top-N), but **gate-tier and budgeted lines are never
   truncated** (auto-commit attribution needs every one), and budgeted counters are always
   computed over the whole tree.
8. `INDEX-BLURB`, `wiki fm stamp` (bump `timestamp:` only when the body changed under
   `git diff -w`), `Neighbors-Left:` trailer respected by the neighbor nudge, `wiki lint --fix`.

## Done means

- Core-only install: 3 hook events, zero PostToolUse, no worktrack code in `plugins/compendium/`;
  a core-only wiki passes every core test.
- Core + worktrack: every behavior test passes; the transition test passes.
- install-smoke passes here, including the rename path.
- Session start measured on Windows, with a target of under 1 s for a core-only wiki, and
  reported honestly against it.
- Full suite green on Windows; reviewer sign-off per phase.
