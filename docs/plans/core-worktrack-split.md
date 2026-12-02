# Plan: split the wiki core from the work-tracking add-on

Status: REVISION 3 (2026-11-30). Revision 2 folded in two independent reviews:
- architecture and coupling, checked against the code;
- migration and rollout, checked against the Claude Code plugin docs.

Revision 3 records the maintainer's answers to the three open decisions (see **Decisions** at
the end):
- rename the repo, marketplace and plugins to `compendium` before the presentation, with no
  legacy shim;
- signals ship in core as an opt-in built-in extension;
- version mismatches use a declared supported range and fail closed outside it.

P0 (Windows) is committed on `fix/windows-portability` (`75f632f`, 789/0 on Windows).

## Why

The repo grew from ~4.8k to ~16k lines in 94 commits. Most of that growth is not the LLM wiki
(Karpathy pattern + OKF format). It is a personal work-management layer: initiatives, a generated
board, a journal, owner queues and a log guard. (Signals, which track outside storylines, are
knowledge rather than work management; they stay in core as an opt-in extension.)

That layer has costs today:
- **Every user pays for it.** Two PostToolUse hooks run on every Write/Edit/Bash in every project
  (~600 ms per call on Windows), and session start takes 4–5.6 s.
- **It is woven into core lifecycle files:** `lint.sh`, `pre-commit`, `auto-commit.sh`,
  `session-status.sh`, and about half of `wikilib.py`.
- **It causes most of the Windows failures** (64 failing tests on the first real Windows run).
- **It makes first-run docs contradict each other.**

**Goal.** A lean core that does three things:
1. sets up a new wiki repo;
2. adopts and maintains an existing wiki;
3. keeps the wiki connected and current: frontmatter, the lint gate, link maintenance and dates.

The work layer becomes opt-in, and the maintainer keeps all of its behavior.

## Research summary

| Ecosystem | Model | Lesson |
|---|---|---|
| Claude Code plugins | `dependencies` in `plugin.json`; same-marketplace dependencies auto-install (on update since v2.1.319); version ranges resolve to `<plugin>--v<ver>` tags; dependency-only "bundle" plugins are documented | Dependencies give an install story. `userConfig` is **per plugin**, so it is not shared between plugins. |
| Claude Code hooks | Hooks from all plugins run **in parallel, in no fixed order**. `${CLAUDE_PLUGIN_ROOT}` points to the plugin's own files only | An add-on step that has to run in order must be **called by core**. |
| Codex plugins | Several plugins per marketplace; hooks are supported once trusted; **no dependency field** | The contract has to live in files inside the wiki, not in the plugin manager. |
| VS Code / JetBrains | Hard dependencies or optional descriptors; the API version is checked at runtime | Core works without the add-on. Version skew is checked at runtime. |
| Obsidian | No dependencies; plugins probe for each other at runtime | Anti-pattern: breakage is silent. Skew must fail loudly. |
| ESLint / Vale / pytest | The host owns a check contract; add-ons register namespaced rules; the user opts in | This is the model for add-on checks in the core gate. |

Sources: code.claude.com/docs/en/plugins/dependencies, /plugins-reference, /hooks,
/plugins/create-marketplace, /plugins/host-marketplace, /plugins/loading;
developers.openai.com/codex/plugins/build; learn.chatgpt.com/docs/hooks; VS Code extension
manifest; JetBrains plugin-dependencies; eslint.org extend/plugins; pytest writing_plugins.

## Decision: a wiki-resident extension, plus a hookless add-on plugin

The first draft proposed "two plugins with a dependency, plus an extension point". Review found a
leaner version of the same idea:

1. **Core owns everything that runs, and in what order.** It generalizes the extension point it
   already has (`status.d/*.sh`) into **phases** that run scripts registered *inside the wiki*:
   - registration: `<wiki>/.wiki/ext/<name>/ext.json`;
   - opt-in: listing the extension under `"extensions"` in `wiki.config.json`.

   Because registration is a file in the wiki, it works in a bare clone, in CI and under Codex.
2. **The worktrack add-on has no hooks.** It drops its reasons to need them:
   - `initiative-caps` (PostToolUse) duplicates gates that `wiki-fm` and the commit gate already
     enforce. Delete it.
   - The log guard reads the session's work events from the Stop payload's `transcript_path`
     (`session-touched.py` already parses transcripts this way). It no longer needs the
     PostToolUse recorder `session-record.py`, so that file goes too.
   - The add-on plugin then ships only:
     - skills: `brief` and `worktrack-setup`;
     - `wiki-brief-facts`;
     - the extension payload that `worktrack-setup` vendors into the wiki.

   This removes three problems at once: unordered parallel hooks, `WIKI_ROOT` being per-plugin
   config for add-on hooks, and per-tool-call latency, including for the maintainer.
3. **Distribution.** One repo and one marketplace, both renamed to `compendium`
   (`TheAndrewStaker/compendium`, `marketplace.json` `"name": "compendium"`):
   - `plugins/compendium/` is core.
   - `plugins/compendium-worktrack/` is the add-on, with
     `"dependencies": ["compendium"]` (bare name, no version range; see Versioning).
   - Codex has no dependency mechanism, so Codex users install both explicitly.

Rejected alternatives:
- **One plugin with config flags:** coworkers would still install and pay for the work layer.
- **A separate repo:** two release streams and cross-marketplace allowlisting, with one maintainer.
- **Add-on hooks that coordinate with core hooks:** impossible, because hook order is undefined.

## Extension contract v1 (owned by core)

```json
{ "api": 1, "name": "worktrack", "version": "<git sha or semver>",
  "gate_codes": ["INIT-FAIL"],
  "phases": {
    "pre-commit-generate": [{"run": "board.py --write", "outputs": ["STATE.md"]}],
    "check":               [{"run": "initiative-check.py"}],
    "stop-pre-commit":     [{"run": "queue-expire.py --commit", "once_per": "day", "skip_exit": 3}],
    "stop":                [{"run": "log-guard.py", "stdin": true}],
    "session-end":         [{"run": "log-guard.py --clear", "stdin": true}],
    "session-context":     [{"run": "board.py --repo {repo}"}],
    "fm-validate":         [{"run": "initiative-validate.py"}],
    "fm-post-write":       [{"run": "board.py --write", "outputs": ["STATE.md"]}]
  } }
```

**Order (core's job).**
- At commit time: `pre-commit-generate` (outputs are staged) → core lint + `check` → commit.
- Inside the Stop commit lock: `stop-pre-commit` → auto-save → `stop`.
- `session-end` runs on SessionEnd only.
- `stop` phases never run when `stop_hook_active` is set.
- `once_per: day` uses a stamp file that core holds in the git dir.

**Output channels.**
- `check`: lines of the form `  <CODE> <path> <message>`, then a closing
  `EXT <name> fail=<n> warn=<n> [counter=<n>…]`.
  - Lines whose code is in `gate_codes` are gate failures. They are printed in
    `WIKI_LINT_GATE_ONLY` mode and parsed by core's per-session gate attribution.
  - Counters feed `advisory_budgets` under the namespace `<name>.<counter>` and the lint-history
    delta.
- `stop` and `session-context`: JSON `{"context": "...", "warn": "...", "block": "..."}`.
  - Core merges `context` into the agent's context and `warn` into `systemMessage`.
  - `block` is merged into core's own exit-2 path.

**Runner environment.** Every phase runs through `wiki-python.sh` (UTF-8, no bytecode), with:
- `WIKI_ROOT`
- `WIKI_EXT_DIR`, `WIKI_EXT_API=1`
- `WIKI_CORE_LIB` (the stable subset below) and `WIKI_CORE_BIN` (core `bin/`, for `wiki-commit`)
- the gate variables passed through: `WIKI_CHECK_INDEX`, `WIKI_LINT_GATE_ONLY`, `GIT_INDEX_FILE`,
  `WIKI_LINT_HOOKS`

**Stable library API v1** (the only `wikilib` names an extension may import): `resolve_root`,
`load_config`, `git_files`, `read`, `git_text`, `fm_block`, `frontmatter_value`, `renamed_from`,
`previous_frontmatter`, `state_dir`.

**These move to `worktracklib`:** `LOG_GUARD_DEFAULTS`, `log_guard_config`, `queue_owner`,
`parse_queue`, `QUEUE_*`, `initiative_issues`, `_board_initiative`, `active_count`, `AIM_LINE`,
`parse_aims`, and the `log_guard`/`aims`/`inbox_*` defaults.

**Fail-closed rules.**
- The commit is refused, with a message naming the extension and the fix, when an extension is
  enabled and its `check` crashes, omits its summary line, declares an unsupported `api`, or has
  missing files.
- Other phases warn and never block.

**Skew (decided: a declared range, VS Code `engines` style).**
- Core declares `API_CURRENT` and `API_SUPPORTED` (today `1` and `[1]`).
- An extension whose `api` is in `API_SUPPORTED` but below `API_CURRENT` runs, with an
  `EXT-API-DEPRECATED` warning that names the fix.
- An `api` above `API_CURRENT`, outside `API_SUPPORTED`, or not an integer: every phase of that
  extension is skipped, and the commit is refused with `EXT-API` and the exact fix command
  (`worktrack-setup` re-vendors core and the extension together).
- The sanctioned way out is removing the extension from `"extensions"` in `wiki.config.json`:
  a visible, committed change. Never `--no-verify`.
- Dropping a version from `API_SUPPORTED` is a breaking change and goes in the CHANGELOG.
- Core reports `EXT-MISSING` and `EXT-MODIFIED` from the extension's vendored manifest.
- Only the add-on can know whether its copy is behind or ahead of the plugin. `worktrack-setup`
  (and `brief`) check that. Core cannot see the add-on's plugin root.

## File placement

**Core (`compendium`)**
- Hooks:
  - `lint-core`, `graph-check`, `missed-links`, `link-mentions`, `wanted-pages`, `neighbor-scope`
  - `stale-source`, `timestamp-drift`, `rubber-stamp`, `frontmatter-portability`, `vocab-check`
  - `reflect-scope`, `rewrite-links`, `stage-source`, `orphans`, `vendor-check`
  - `gate-log`, `gate-proof`
  - `session-touched` (core gate attribution uses it) and `user-turns` (generic transcript reader)
  - `wikilib`, minus the worktrack part
  - `wiki-python.sh`, `lint.sh`, `pre-commit`, `auto-commit.sh`, `session-status.sh`
- bin: `wiki`, `wiki-query`, `wiki-eval`, `wiki-okf`, `wiki-links`, `wiki-scaffold`, `wiki-vendor`,
  `wiki-commit`, `wiki-fm`.
  - `wiki-fm` becomes generic: get/set plus the date stamp.
  - Its initiative `next_set` stamping, `caps` and `backfill-next` move out.
- Built-in extension `signals` (in-tree under `ext/signals/`): `signals-board.py` and
  `templates/signal.md` (~293 lines, no worktrack coupling). It is enabled by the existing
  `"signals"` key in `wiki.config.json` and costs nothing when that key is absent. It uses the
  same contract as worktrack (`pre-commit-generate` for the index block, `check`,
  `session-context` for `--due`). That makes it the contract's second consumer, which keeps the
  contract from being shaped around worktrack.
- Skills: `wiki-setup`, `wiki-init`, `ingest-source` (signals section kept, conditional on the
  config key), `meeting-notes`,
  `query`, `reflect` (aims removed), `audit`, `merge-split`, `wrap` (initiative/journal steps
  removed).
- Defaults and templates lose `initiatives/` and `open-asks/`. This covers `wikilib` `DEFAULTS`
  (`content_dirs`, `prose_dirs`), `wiki-okf`, the `templates/tree/*` index stubs,
  `wiki.config.json`, and the `KNOWLEDGE.md` sections. Those move into the add-on's setup.
- Delete `inbox-check.py`: it polices a retired convention.

**Add-on (`compendium-worktrack`)**
- Extension payload: `board.py`, `initiative-check.py`, `initiative-validate.py` (split from
  `wiki-fm`), `queue-expire.py`, `journal-append.sh`, `log-guard.py` (reads the transcript), and
  `worktracklib.py`.
- Skills: `brief`, `worktrack-setup`.
- Also ships: `wiki-brief-facts`, the `STATE.md` board template, the `initiatives/` and
  `open-asks/` stubs, and a marked `AGENTS.md` contract section.
- Deleted: `initiative-caps.py` and `session-record.py`.


## Core lint redesign (the honest assessment, folded in)

**Strengths to keep.**
- Deterministic, commit-gated and fail-closed. Most OSS LLM-wiki lints are an on-demand LLM report.
- Budgets work as ratchets.
- Delta mode judges the commit, not the whole wiki.
- Neighbor nudges carry reasons.
- Staleness is driven by sources.

**Problems measured on a real wiki.**
- A lint run takes 12 s on Windows: about 12 Python processes, each re-reading the corpus.
- It prints 148 lines and 31 counters, `stale:106` among them. That is noise agents learn to skip.
- A new hard gate (`fm-hash`) fails a wiki that passed the older engine.
- The bash glue parses the counters with `sed`.
- Only two rules can fix what they find.

**Target.**
- **One engine.** `wiki lint` runs in one process, with one parse and one link graph, through a
  rule registry. Each rule has an id, a severity, a docs line and an optional `--fix`.
  Extension `check` phases plug into the same registry.
- **Three tiers:**
  - **Gate:** broken links, bad or duplicate YAML, missing `type:`, and opt-in orphans/unindexed.
  - **Fix:** index rows, date stamps, link mentions.
  - **Report:** a ranked top-N list.
- **Speed:** at commit time, check changed pages plus their neighbors; check the full wiki on
  demand or in CI. Target under 1 s at commit.
- **Rule lifecycle:** a new rule ships as a warning for one release before it can gate.
- **Link and date maintenance.** Today the walk is one hop up, through inbound links and
  `synthesized_from`; it never goes down and is never transitive; dates are written by the agent.
  Changes:
  - `INDEX-BLURB`: when a page's title or description changes, its `index.md` row is flagged.
  - `wiki fm stamp`: bumps `timestamp:` only when the body changed under `git diff -w`.
  - A `Neighbors-Left:` commit trailer records a deliberate "leave it", so the nudge does not
    repeat.
  - Transitive staleness stays with `reflect`, on purpose.

## Versioning

**Before the first public release: no versions anywhere.**
- Bare-name dependencies.
- Every commit is an update, as today.
- Skew is caught at runtime by the extension's `api` range check (see Skew).

**At the first public release: version both plugins together.**
- Set `version`, run `claude plugin tag` for each plugin, and switch to `~x.y` ranges.
- Never mix tagged and untagged plugins: a tagged core would freeze while an untagged add-on
  follows `main`.

## Config and root resolution

- **Add-on config moves under `"worktrack": {…}`:** `initiative_schema`, `log_guard`, `aims`,
  owner/queue keys, `planning_active_days`, `repos_root`.
  - Core accepts the old top-level keys for one release and prints a `CONFIG-MOVED` advisory.
  - `wiki migrate-config` rewrites them.
- **`WIKI_ROOT` is stored per plugin**, under `pluginConfigs["compendium@compendium"]`.
  - No legacy fallback. The only existing install is the maintainer's work machine, and the
    cutover runbook configures it by hand. When `WIKI_ROOT` is unset and `~/wiki` does not
    exist, session start prints the `claude plugin configure compendium@compendium` command.
  - The add-on has no hooks, so it needs no root setting. Its skills read the root from
    `${user_config.WIKI_ROOT}` of core or from `$WIKI_ROOT`.
  - The add-on's skills must resolve core's option. Verify this in P1; if they can't, fall back
    to `$WIKI_ROOT` and `~/wiki`.
- **Power-user allowlist `.gitignore`:** add `!/.wiki/`. Otherwise a second clone has the
  extension enabled but its files missing, and every commit is refused.

## Rollout, and how agents at work learn about the split

Constraint: the work install (`llm-wiki-plugin@llm-wiki-plugin`) auto-updates from `main`. An
update must never drop the board, the log guard or the journal without saying so loudly.

**Decided: rename before the presentation, no shim.** The install key is `plugin@marketplace`,
and renaming the plugin to `compendium` already resets the work machine's `pluginConfigs` entry.
Renaming the marketplace at the same time adds one step there, and there is exactly one
existing install. Coworkers then install `compendium@compendium` from day one, with nothing to
migrate. Marketplace renames are not documented, so P3's upgrade test proves the path before
the work machine is touched.

1. **No bundle shim.** The repo root loses `hooks/`, `skills/` and `bin/`. The old plugin entry
   leaves `marketplace.json`, and the old install is removed by hand in the runbook. GitHub
   redirects the old repo URL, so the old marketplace keeps fetching until it is removed.
   Auto-update stays off on the work machine from before the merge until the cutover ends.
2. **Core detects two states and tells both the human (`systemMessage`) and the agent
   (`additionalContext`):**
   - **(a)** the wiki has worktrack config (`initiative_schema`/`log_guard`/board markers), but
     no extension is registered and the add-on plugin is absent: "install
     compendium-worktrack@compendium".
   - **(b)** the add-on is present but not registered in the wiki: "run worktrack-setup".
3. **Re-vendoring.**
   - The work wiki's vendored `pre-commit` keeps calling `board.py` directly until it is
     re-vendored, so nothing breaks before then.
   - `wiki-vendor --install` (core only) **refuses** when the wiki has worktrack config but no
     registered extension. It points to `worktrack-setup`, which re-vendors core and the
     extension in one commit.
   - Leftover add-on files in `<wiki>/hooks/` are reported as `VENDOR-ORPHAN`, with the command
     to move them.
4. **Contract text.**
   - `<wiki>/AGENTS.md` keeps only the core rules.
   - `worktrack-setup` adds a marked `<!-- worktrack:begin/end -->` section: initiatives,
     `wiki-fm`, journal, board.
   - The new `journal-append` path replaces the old `<wiki>/hooks/journal-append.sh` everywhere,
     including in `log-guard`'s messages.
5. **Records.**
   - Repo: a CHANGELOG "Migration" entry and `docs/MIGRATING-0.2.md`.
   - Work wiki: `decisions/plugin-split.md` (reason, runbook, rollback) plus an initiative
     update, so any agent reading the wiki finds them.
   - Repo `AGENTS.md`: the boundary rule. Core must not name or import an add-on; an add-on
     reaches core only through the contract and the stable library API. A test enforces it.
   - Grep the work wiki's `CLAUDE.md`/`AGENTS.md` for `llm-wiki-plugin:` skill references and
     update them.
6. **Codex.**
   - The Codex marketplace gets `compendium` and `compendium-worktrack` entries; the
     `llm-wiki-plugin` entry is removed.
   - Each plugin directory gets its own `.codex-plugin/plugin.json`.
   - Document that under Codex only git pre-commit phases run (auto-commit is a no-op there).
7. **Before a coworker ever installs:**
   - Rewrite the README and INSTALL so the path is:
     `/plugin marketplace add TheAndrewStaker/compendium` →
     `/plugin install compendium@compendium` → configure `WIKI_ROOT` →
     `/compendium:wiki-setup`.
   - Note that auto-update is off by default for third-party marketplaces, and that Windows needs
     Git Bash plus python.org Python.
   - Fix the hardcoded `/plugin configure llm-wiki-plugin` in `wiki-setup`.

### Work-machine cutover runbook

1. Check that `claude --version` is ≥ 2.1.319. Record the current `WIKI_ROOT` from
   `pluginConfigs` in `~/.claude/settings.json`.
2. **Before the merge:** turn auto-update off for the `llm-wiki-plugin` marketplace in
   `/plugin`.
3. Get the work wiki to a clean, pushed state.
4. Maintainer: merge the split, rename the GitHub repo to `compendium`; the `pre-split` tag
   already exists.
5. Run `/plugin marketplace add TheAndrewStaker/compendium`, then
   `/plugin install compendium@compendium` and `/plugin install compendium-worktrack@compendium`.
6. Run `claude plugin configure compendium@compendium --values-stdin` with the recorded root.
7. Run `/plugin uninstall llm-wiki-plugin@llm-wiki-plugin`, then `/reload-plugins`. Run
   `claude plugin list` and confirm only `compendium` and `compendium-worktrack` are enabled
   (no duplicate hooks).
8. Restart and read session start. Expect state (b): "run worktrack-setup".
9. Run `worktrack-setup`. It re-vendors core and the extension, migrates the config and adds the
   `AGENTS.md` section, all in one wiki commit.
10. Make a test commit. Check that the board regenerates, the initiative gate refuses a bad
    value, and the log guard speaks at Stop.
11. Look inside the old plugin's data directory (`~/.claude/plugins/data/` entry for
    `llm-wiki-plugin`). Copy anything worth keeping, then run
    `/plugin marketplace remove llm-wiki-plugin`; that deletes the directory.
12. Codex: add the `compendium` marketplace, add both plugins, remove the old entry, and check
    `$WIKI_ROOT`.
13. Turn auto-update on for the `compendium` marketplace.

### Rollback

**Before release:**
- Tag the last single-plugin commit `pre-split`.
- Keep this rollback procedure in `decisions/plugin-split.md`.

**To roll back:**
1. Disable both new plugins.
2. If the old marketplace was already removed (runbook step 11), re-add it pinned to the old
   commit: `extraKnownMarketplaces` entry `llm-wiki-plugin` with the repo source and
   `ref: "pre-split"` (the maintainer edits this by hand). Otherwise just pin its `ref`.
3. Reinstall `llm-wiki-plugin@llm-wiki-plugin` and configure `WIKI_ROOT`.
4. Run `/reload-plugins`.
5. Run `git revert` on the wiki's re-vendor commit.

Until step 10 of the runbook passes, do not run `marketplace remove` on the old marketplace:
it deletes plugin data and makes rollback slower.

## Phases

Every phase ends green on Windows, macOS and Linux CI.

- **P0:** Windows portability fixes, committed on `fix/windows-portability` (`75f632f`,
  789/0 on Windows). Remaining: merge, plus the Windows/macOS/Linux CI matrix.
- **P1, extension points with no behavior change:**
  - Add the phase runner and contract v1.
  - Rewire `pre-commit`, `lint.sh` (including its fail-closed script list), `auto-commit.sh`
    (`GATE_RE`, gate-only filter, lock) and `session-status.sh`, so the existing add-on scripts
    run *through* phases from an in-repo test extension.
  - Make the log guard read the transcript; delete `initiative-caps` and `session-record`.
  - Implement the `api` range check (`API_CURRENT`/`API_SUPPORTED`, `EXT-API`,
    `EXT-API-DEPRECATED`) with tests for each branch.
  - Move signals behind the contract as the in-tree `signals` extension.
  - Acceptance: `auto-commit.sh`/`session-status.sh`/`lint.sh`/`pre-commit` contain no add-on
    names, and all of `tests/run.sh` passes.
- **P2, move the code:**
  - Create `plugins/compendium` and `plugins/compendium-worktrack`.
  - Split `wikilib` (into `worktracklib`), `wiki-fm`, templates and `tests/run.sh`.
  - Add the boundary test.
- **P3, marketplace and migration:**
  - Rename: `marketplace.json` `"name": "compendium"`, then the GitHub repo. Every install string
    and `/plugin configure` reference in docs and skills changes with it.
  - The two detection states, `migrate-config`, the vendor refusal, Codex entries, the migration
    doc.
  - Rename test in `install-smoke.sh`, run before the work cutover: install the `pre-split`
    commit as `llm-wiki-plugin@llm-wiki-plugin`, then follow runbook steps 5–7 against the
    renamed marketplace. Assert: both new plugins are enabled; the old install keeps working
    until uninstalled (and what the old marketplace does after its `name` changes); no hook
    runs twice; `WIKI_ROOT` is read from `compendium@compendium`.
- **P4, slim the core docs:**
  - `KNOWLEDGE.md` under ~800 words.
  - A template config of ~10 keys.
  - One `STATE.md` story.
  - The README/INSTALL install path above.
- **P5, core lint engine redesign** (section above).

## Exit criteria (restated honestly)

- **Core-only install:** zero PostToolUse hooks, and session start under 1 s on Windows.
- **Core + worktrack:** every current behavior test passes, still with zero PostToolUse hooks.
- **Work machine:** cuts over by the 12-step runbook. The steps that need a person are configure
  and `worktrack-setup`, and session start announces both.

## Decisions (2026-11-30)

| Decision | Choice | Rejected | Why |
|---|---|---|---|
| Names and rename timing | Repo, marketplace and plugins become `compendium` / `compendium-worktrack` before the presentation; no legacy shim | Plugin rename only (`compendium@llm-wiki-plugin` forever); no rename; rename after the presentation | One existing install, which the split already reconfigures by hand. After the presentation every coworker would be a migration, and auto-update is off for third-party marketplaces. |
| Signals | Core, opt-in, as an in-tree extension on the same contract | Inside worktrack; a third plugin `compendium-signals` | Tracking outside storylines is ingest, not work management. ~293 lines with no worktrack coupling. A second consumer keeps the contract general. |
| Version mismatch | Declared range: older supported versions run with a warning; anything else fails the commit with the fix command | Fail on any mismatch; warn only | Warn-only silently skips the initiative gate. A range costs nothing at `api:1` and is ready for `api:2`. |
