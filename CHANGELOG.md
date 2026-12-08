# Changelog

This project follows Keep a Changelog and intends to use Semantic Versioning after its first public release.

## [Unreleased]

### Added

- **Session-context ceilings per provider (`context_blocks`, opt-in).** A wiki that sets
  `context_blocks` in wiki.config.json (`{provider ID: ceiling in chars}`) declares a ceiling
  for each session-context provider: `ext:<extension>:<id>` for an extension step (a new
  optional `"id"` on the manifest step; the built-in signals step is `ext:signals:due`) and
  `status.d/<file>` for a tracked drop-in. The commit gate refuses a step with no id or a
  duplicate one, a provider with no ceiling, a ceiling naming no provider, a ceiling that is
  not a positive whole number, `null` or any non-map value, and ceilings that with the core
  reserve (`wikilib.CONTEXT_CORE_RESERVE`, 1500) sum past the effective cap (`CONTEXT-BLOCKS`
  lines). It reads the staged config, the staged resident manifests and the tracked drop-in
  list, and runs no provider. At session start such a wiki leaves out any provider with no
  ceiling (a local, unstaged one) with one warning line. A wiki without the key is unchanged
  (section 60). At session start such a wiki also holds each provider to its ceiling: a block
  over it is cut at a line and ends with `(cut: N more chars; the whole block: <command>)`,
  the pointer counted in the ceiling; `session-status.py --block <ID> [--repo NAME]` prints
  that provider's whole output for the same repository. A ceiling too small for the pointer
  moves the block to the owner's line. Core's own text is held to the reserve by shortening
  the auto-commit failure excerpt, which then points to the whole log. On Antigravity, whose
  adapter joins context and warnings in one message, the warnings get what the context leaves
  of the cap (every wiki). Such a wiki also records each session start, and each block it cut
  or left out, in `<git dir>/compendium/context-events.tsv` (machine-local, newest 500 lines),
  and `lint.py --scheduled` reports them: a `  CONTEXT-CUT <ID> <state> <size> of <ceiling>
  chars, N time(s), last <time> (repo ...)` line per block and state, and
  `context-cuts=N context-starts=M` on the `SCHEDULED` line, counting events after the
  `--since` commit (else the last 24 hours). A wiki without the key records nothing and
  reports 0.
- **Hook context budget.** Claude Code saves a hook string over 10,000 characters to a file and
  shows the model only its first 2,000. SessionStart and SubagentStart now hold
  `additionalContext` and `systemMessage` to `context_max_chars` (wiki.config.json, default 9000,
  clamped to 10000 with a warning). The context is assembled as blocks; over the cap, whole
  blocks are dropped from the lowest priority up (wiki root line, compaction note, other core
  notes, extension steps in order, `status.d` drop-ins in filename order), a block alone over
  the cap is cut at a line boundary, each one leaves a line naming it and how to see it, and
  systemMessage warns `session context over budget: N of CAP chars; dropped: ...`. Under the cap
  the output is unchanged. `ext.py run session-context|subagent-context` also returns each step's
  context under `steps` (api 1 keys unchanged). `session-status.py --measure [WIKI_ROOT]` lists
  the blocks and exits 1 when any is dropped (section 54).
- **subagent-context phase deadline.** All steps together get 5 s (`ext.DEADLINES`); a step past
  it is skipped with `EXT-DEADLINE` (section 54).
- **Subagents get extension context.** A subagent gets no session start, so nothing an
  extension says at session start reached it. Core now registers SubagentStart
  (`hooks/subagent-context.sh`) and runs a new optional phase, `subagent-context` (2 s per step,
  read-only, payload on stdin), returning its text as the subagent's `additionalContext` under
  the wiki root. Silent when the wiki is not set up or nothing is enabled. Additive within api 1:
  an older core skips the phase (section 32).
- **Wrap checks for repeats and stale focus.** It works from the user's turns after a compaction
  (`user-turns.py`), checks a failure against `decisions/` and `concepts/` and records a recurrence as
  a dated section, brings the STATE entries it touched up to date, records `verified` when it adds a
  source it checked, keeps agent memory to pointers, and reports any step it skipped (section 53).
- **Antigravity CLI support (untested live).** `.antigravity-plugin/plugin.json` and a root
  `hooks.json` load the skills, the SessionStart report and the per-turn Stop commit.
  `hooks/harness.py` translates Antigravity's camelCase payload and its output at the process
  boundary, so the hook bodies keep one contract: session context arrives as `injectSteps`, and a
  commit-gate block is `{"decision":"continue"}` at exit 0 (Antigravity fails open on a non-zero
  exit). A turn the user cancelled, or one that hit an error or a limit, is never forced on.
  Writes in Antigravity transcripts (`write_file`, `edit_file`, `run_command`) are attributed.
  See INSTALL section 3b; section 52 is the contract.

### Migration

- **Reflect sorts findings by who can settle them.** A reflection log now has `## Applied from
  sources` (edits a primary source settles: shown and applied after one "go", in their own
  revertable commit), `## Questions for the owner` (at most 3, about current state only the owner
  knows, asked before anything is written) and `## Proposals` (the checkboxes, as before), plus
  `## Checked, still holds`. A wiki page is never evidence for an applied edit or a hold:
  `hooks/reflect-log-check.py` refuses such items before the log is committed. An answer is written
  on the fact's home page only. Older logs keep working: their checkbox items are proposals.

- **Pointer pages use OKF's `resource`.** `wiki pointer` writes the target URL as `resource:` (OKF's
  field for the asset a page describes), not `remote_url`. Old pages keep passing; `wiki lint --fix`
  renames the key and the export writes `resource`. `remote_path` and `audience` are unchanged.
- **Renamed to compendium.** Plugin and marketplace are `compendium@compendium` (repository
  `TheAndrewStaker/compendium`); skills are `/compendium:<skill>`. Installed settings do not carry
  over: follow `docs/MIGRATING-0.2.md` (install, configure `WIKI_ROOT`, remove the old install).
- **Work tracking is now an add-on.** The repository ships two plugins from one marketplace: the
  core wiki (`plugins/compendium/`) and the work-tracking add-on (`plugins/compendium-worktrack/`,
  hookless, depends on the core). A wiki that used initiatives, the board, the owner queue, the
  journal or the log guard is told at every session start and Stop that work tracking is not
  running until it runs the add-on's `worktrack-setup` skill: `worktrack setup --stage` (vendor the
  extension into `.wiki/ext/worktrack/`, register it, add its folders), then the core refresh
  (`wiki-vendor --install`), then `worktrack setup --finish` (optional `--migrate-config`, a report
  of stale instructions, one commit). Until then the wiki's old engine keeps gating, both at a
  terminal commit and at auto-commit, and the core refresh refuses (`--force-core-only` overrides).
  Moving the settings under `"worktrack"` is optional; do it only once every machine runs the new
  plugins.
- **Core stands alone (2026-12-04): work tracking left this repository.** The add-on and its
  tests moved, with history, to a private repository of their own (`compendium-worktrack`); the
  marketplaces list only `compendium`. Nothing of it runs in core: the post-commit hook,
  the old-wiki detection (`LEGACY`, `wiki-vendor --force-core-only`, `extensions_declined`) and the
  `wiki-fm caps`/`backfill-next` stubs are gone. Migrating an old wiki without the add-on removes
  the old engine's work-tracking files (unedited ones only); its initiative, queue and journal
  pages stay ordinary pages.
- **The extension seam is four points, and off costs nothing (api 1, `hooks/ext.py`, 498 → ~190
  lines).** Phases: `pre-commit-generate` and `check` inside the commit gate, `session-context`
  at session start, `stop` once per turn. Dropped: `session-end` (no consumer), `stop-pre-commit`,
  `post-commit` and `fm-validate` (an extension does that work itself: its own git hook or CLI),
  and the step options `if_exists`, `label`, `stdin` (the payload always goes to JSON phases),
  `stream`/`stderr` (generate output goes to stderr), `index`, `once_per`, `skip_exit`, the
  `{repo}`/`{ext}` placeholders (`WIKI_REPO` is exported) and the api deprecation window (api
  must be 1). With no extension enabled, the pre-commit hook starts no process for it, session
  start makes no git call for it, and every phase returns before any spawn; section 32 checks
  this with tripwires and a fixture extension (`tests/fixtures/ext-demo/`). `wiki-fm set` no
  longer asks extensions before writing; the commit gate judges the result.
  **For the work-tracking add-on** (its repository's next change): move `stop-pre-commit` steps
  (queue expiry) into `stop` with their own once-a-day stamp; replace `fm-validate` with the add-on's
  own `set` command; install its own `post-commit` git hook for issue sync; read `WIKI_REPO`
  instead of `--repo {repo}`; list `STATE.md` under the board step's `outputs` (was `index`); print plain context instead of
  `label`, and check `if_exists` in its scripts.

### Changed

- **A page's link to itself no longer satisfies the orphan check** (an in-page `[top](page.md#x)`
  is not a way in). A wiki with an `orphan` budget whose page was reached only by itself now fails
  its next commit, any commit, until that page gets a line in its folder's `index.md`.
- **Staleness is type-aware and OKF's own fields decide (2026-12-04).** `wikilib.stale_reason`:
  a superseded or deprecated page is never stale; a page with `stale_after:` is stale exactly when
  that date has passed (an unparseable one counts as passed; OKF 5.5); otherwise an evergreen page
  is stale when the later of `generated` and `verified` is older than `stale_days`. Dated records
  (`stale_exempt_types`, default decision-log, decision, analysis, notes, note, archive) are
  exempt. Lint's `STALE` line names the reason. On a 272-page wiki: 118 -> 71 stale.
- **`verified` keeps one event per actor** (newest wins), so a process re-check no longer erases
  a person's sign-off; `wiki-fm set --by ACTOR` records who; block lists are read.
- **OKF fields kept and written as the spec says.** Export keeps a source's `id`, `title`,
  `author` and `last_modified`; `wiki lint --fix` strips frontmatter from subdirectory
  `index.md` files (OKF 8, new `PORT-INDEXFM` advisory) and adds `status: deprecated` beside
  `superseded_by:`; wrap and merge-split write that pair. Dates and date ranges in `sources:`
  are prose, not missing files.
- **Extension steps run under time limits** (`pre-commit-generate` and `check` 10 s,
  `session-context` and `stop` 2 s; the process tree is killed). A timed-out `check` fails
  closed (`EXT-TIMEOUT`); every extension error names the way out (unlist it).
- **wrap: look before you file.** Concepts and entities are updated in place; a dated record
  gets a new page linked to the old one, never overwritten. Wrap also re-checks up to 3 stale
  pages on the session's subject.
- **reflect records what still holds.** Pages with no finding come back as "holds" with one
  evidence quote and are recorded `verified=now` (as the process, never `human:`) when ticked.
  The scope takes due pages longest-unchecked first, so consecutive passes move on
  (`reflect-scope.py --type T --cap N`). Small passes (5 or fewer proposals, no genuine
  contradiction) are confirmed in chat; a harness without subagents reviews inline, capped at 6.
- **Lint 3x faster.** `missed-links` compiles each title once and prefilters by substring:
  3.3 s -> 0.23 s, full lint 4.6 -> 1.4 s on 272 pages, identical output.
- **`migrate` skill and `wiki-migrate`: upgrade a wiki from any earlier engine and check it.**
  `check` (read-only, counts only), `start` (a `migrate/<date>` branch, or `--worktree` to leave
  the wiki's own checkout alone), `apply` (engine refresh, then OKF field names, each committed
  through the gate), `verify` (page text identical; every frontmatter key and value kept; other
  files kept; no lint counter rises; the gate refuses a broken link and accepts a clean edit;
  the OKF export; lint time) with a PASS/FAIL report. Section 41 migrates a wiki built on each
  of five engine eras, back to July 2026, and checks that a lost value, a lost STATE line, a
  lost raw file and changed page text each fail verify.
- **Migration hardening from review.** `verify` compared only key names, dates and sources,
  exempted any `STATE.md`/`AGENTS.md` wholesale and ignored non-page files, so it could pass
  after a loss; it now compares every frontmatter value, requires the root landmarks to keep
  every line outside generated sections, adds a `files` check, and fails when lint prints no
  summary. `apply` committed on whatever branch was checked out; it now runs only on the
  migration branch. Recovering from a gate refusal by committing by hand made verify fail (the
  commit was not recognised as the migration's); apply now commits the fix itself.
- **Migration hardening, second review.** Pages with a non-ASCII file name were invisible:
  git quotes such paths by default, so lint, the OKF conversion and verify all skipped them;
  every page listing now reads paths unquoted (`-z` or `core.quotePath=false`) and as UTF-8.
  A page that is not valid UTF-8 is left unchanged by the conversion and skipped, named, by
  `wiki-okf` (which crashed on it); verify compares bytes, so a lost byte cannot pass. Verify
  now compares each page's frontmatter with what the conversion makes of the base page, every
  value included, so a page the conversion rightly leaves alone (both date names, a non-date
  `timestamp`) no longer fails. `apply` accepts a dirty tree only after it stopped at the gate
  itself (another session's change is refused, not committed under the migration's subject),
  and after a gate refusal in the conversion it commits under the conversion's subject. Only
  the engine's own generated sections (closed) are exempt in STATE/AGENTS.md; a list setting may
  gain entries. `vendor-check` and `worktrack` hash CRLF as LF like `wiki-vendor`.
- **Migration hardening, third review.** The conversion turned a structured `synthesized_from`
  entry (a path with a note under it) into one `resource`, dropping the rest, and verify, which
  compared against the conversion, could not see it. Such a page is now left for a person, and
  verify separately requires every value under a renamed key to survive. apply's stopped-at-gate
  marker names its step, base and branch, is written before each step and cleared when apply
  finishes; `start` clears an abandoned run's marker, so it cannot let a foreign change in or
  skip the engine refresh. Verify relinks only inside markdown links, fails a file it cannot
  read, and reads the OKF actor from the committed config. Every git a script starts now runs
  with `core.quotePath=false` (set once in `wikilib`), and `wiki-commit` decodes git output as
  UTF-8, so a non-ASCII page is no longer left staged in reverse after a commit.
- **The Stop/SessionEnd hook runs in one interpreter (`hooks/auto-commit.py`).** The bash
  version started Python seven times per turn through the launcher (~180 ms each on Windows)
  plus a dozen git calls; the lint gate, attribution, extension phases and `wiki-commit` now
  run in-process, and one `git status --porcelain=v2 --branch` answers dirty, upstream and
  ahead. `auto-commit.sh` is a thin launcher (no `uname`, no pipe, `exec`; the Windows
  interpreter probe is cached). SessionEnd, which Claude Code cuts off after 1.5 s (a plugin's
  `timeout` does not raise it), hands a dirty tree to a detached worker and returns; the worker
  writes the `end` line to `session-end.log`. The lock judges a holder by its age (and, on
  POSIX, its pid): `os.kill(pid, 0)` would terminate a process on Windows. `auto-commit.py`
  runs from the plugin like the launcher, so `wiki-vendor` does not vendor it.
- **Tests: sections 30 and 43 run on Windows.** Their `gh` stub was an extensionless Python
  script, which Windows cannot start (`subprocess.run(["gh", ...])` finds only `.exe`); the new
  `exe_stub` helper in `tests/lib.sh` also builds `gh.exe` there, as pip builds console
  scripts. The issue-sync lock checks use the sync's own `acquire` (no `fcntl` on Windows), the
  stub dir goes on PATH in its `/c/...` form, and the no-`gh` case keeps Python and git on PATH.
- **Tests: `42-auto-commit-contract`** pins the Stop/SessionEnd hook's contract (another
  session's staging untouched, Codex exits, `session-end.log`, stale-lock takeover, lock release
  on a block, relative invocation).
- **Fix: a stale `.push-failed` breadcrumb stayed after the owner pushed by hand;** it is cleared
  when nothing is ahead. `auto-commit.sh` invoked by a relative path silently did nothing.
- **Fix: on Windows (`core.autocrlf`), a CRLF checkout of the engine looked locally edited.**
  `wiki-vendor` kept retired engine files it should remove and rewrote identical ones (git then
  listed them as modified with no diff). Hashes now read CRLF as LF, and unchanged files are left
  alone. Found running the `--worktree` test on Windows.
- **Fix: `auto_push` pushed on every turn, even with nothing to send.** The Stop hook ran
  `git push` after each turn whenever a remote was configured: a network round trip (1.5 s
  measured) per turn for nothing. It now pushes only when HEAD is ahead of its upstream, so a
  commit a failed push left behind still goes on the next turn. Stop with nothing to commit:
  3.7 s → 2.4–2.9 s on Windows; the rest is interpreter starts (section 13 covers push).
- **Fix: the migration's own commits counted as edits.** On the first real migration (269
  pages), drift rose from 11 to 246 and the first lint took 38 s, because drift, neighbor-scope
  and rubber-stamp read "last commit" as the 257-page key rename. wiki-migrate's commits are
  now recognised (`wikilib.MIGRATE_COMMIT_RE`): drift skips them, and the two last-commit
  checks treat them as no change, as they already did for frontmatter-only edits. Lint: 4.9 s.
- **Fix: a wiki vendored before `VENDOR.manifest` could not set up work tracking.**
  `worktrack setup --stage` needed the refreshed core, and the refresh refused until `--stage`
  ran. `--stage` now reads core defaults from the installed core plugin when the wiki's engine
  is too old to carry them.
- **Fix: `wiki-commit` left a moved file staged.** Syncing the shared index after a commit
  missed the old path of a rename, so `git status` showed it as added and deleted.
- **Fix: double-quoted frontmatter values are unescaped.** A Windows path the migration writes
  as `"C:\\dev\\..."` read back with doubled backslashes, so freshness checks looked for the
  wrong file. Single-quoted `''` reads as one quote.
- **Fix: `fm-hash` misread a quoted value in a list item** (`- resource: "... #6519 ..."`) as
  cut at a comment, refusing a valid migration.
- **`wiki-okf validate` agrees with Google's reference validator.** Only what OKF v0.3 makes an
  error fails (unparseable frontmatter, frontmatter on a reserved file, a bad `log.md`); a bad
  status, timestamp or trust entry is a named `WARN`, and `--strict` fails on warnings. The
  reference validator is pinned in `tests/vendor/okf/` (Apache-2.0) and the new test section 40
  holds the two in agreement and checks that an export passes it with no warnings.
- **Answers say how far each page can be trusted.** `wiki-query --trust [PAGE...]` prints each
  page's OKF tier (unverified / machine-confirmed / human-reviewed, counting only verifications
  not older than `generated.at`), status and staleness; `--unverified` and `--stale` list those
  pages. The `query` skill ends each answer with a "Pages used" list from it. Added after an
  eval against Google's okf-consume (`evals/okf-consume/`), where this was the one gap.
- **`wiki-query` searches a folder git does not track** (an exported bundle, a copy) by reading
  the files on disk, and leaves no `catalog.tsv` there; it used to return nothing.
- **The OKF export passes Google's reference validator** (0 errors, 5 warnings on a 265-page
  wiki, down from 274): keys OKF does not define leave as `x-compendium-<name>` (`aliases`
  excepted), dates become date-times, `superseded_by` becomes a bundle-root path, the root
  `index.md` gains `title` (and `description` / `license` from `okf` in `wiki.config.json`),
  and the legacy `timestamp` is dropped once `generated` is written.
- **The commit gate parses frontmatter as YAML** when PyYAML is installed (OKF's one hard
  producer rule). A page this commit writes that does not parse fails with the line and a fix
  hint; an untouched one is reported as `YAML-PARSE` and never blocks someone else's commit.
  Without PyYAML the stdlib heuristic runs as before.
- **`wiki-okf export` skips a page whose frontmatter does not parse** and names it (`SKIPPED`),
  instead of refusing the whole bundle.
- **Pages use OKF v0.3 field names natively.** `sources:` (a list of `- resource:` entries) replaces
  `synthesized_from:`; `generated: {by, at}` replaces `timestamp:`; `verified: {by, at}` replaces
  `reviewed:` and is written by the agent after a re-check (`wiki-fm set <page> verified=now`), never
  by hand. The actor is `okf.actor` (default `process:compendium`). Every reader still accepts the
  old keys, `wiki-fm set` converts a legacy key in place, and `wiki lint --fix` migrates a whole wiki
  (frontmatter only, original dates kept; on a 265-page wiki every lint counter is unchanged).
  `type_requirements` for notes and analysis now name `sources`. The export writes
  `okf_version: "0.3"`, keeps date-only dates (valid in v0.3), never exports a local path, and
  exports free-text sources only with `okf.export_descriptors`.
- **Fix: non-ASCII pages read as changed when run outside the launcher.** `wikilib.git_text` decoded
  `git show` with the Windows code page, so `wiki-fm stamp` and `lint --fix` restamped every page
  with an em dash. It now decodes UTF-8.

- **Setup asks fixed questions in one form.** `wiki-setup` asks the same words every run: the
  location, your name, which tools should know about the wiki (Claude Code recommended, Codex,
  Obsidian), and whether you want a backup copy elsewhere ("No, this computer only" is the
  default, with a note that work notes belong only where your employer approves). Git and the
  commit gate are always set up and commit locally; a remote is added only when you give an
  address, and `auto_push` stays off unless you ask. `wiki-scaffold --owner` writes your name and
  the template carries every other default (topology `single-wiki`, corroboration, review gates),
  so the agent hand-edits nothing. Writing style and the source inbox are not asked. Its first
  probe no longer shows a red "failed" on a new machine.
- **A page a commit writes must carry `type:`.** OKF's one required field was only reported. Now
  `NO-TYPE` names an untyped page the commit adds or changes, counted by the new `no_type_changed`
  budget (0 in a new wiki's template). Untouched legacy pages are still only reported, so they
  never block an unrelated commit.
- **Wikilinks to existing pages are flagged.** The contract says links to existing pages are
  relative markdown links even when another tool (Obsidian's agent skill, for one) suggests
  `[[wikilinks]]`; `[[name]]` stays the marker for a page not yet written (`WANTED`). A `[[name]]`
  that resolves to an existing page is reported as `WIKILINK` with the relative link to use (or
  the candidates, when ambiguous), counted by the new `wikilinks` budget, which a new wiki's
  template sets to 0: GitHub does not render wikilinks and the link checks do not follow them.
- **One writing rule instead of a voice choice.** The template `AGENTS.md` tells agents to write
  pages "to be reread cold": concise but self-contained, terms defined, why as well as what, no
  reliance on the session that wrote them. The old "Owner / voice" answer was read by nothing.
- **Sources are copied in, large files moved out.** `stage-source.py` copies into committed
  `sources/` (citations survive a clone; the original stays put) and refuses a file over the new
  `large_file_mb` (default 25) with exit 3; `--media` then moves it into the gitignored
  `sources-media/` and marks its ledger row `local_only`. Lint gates any staged file over the
  limit (`LARGE-FILE`), so auto-commit holds it back and commits the rest. meeting-notes looks for
  transcripts in the new `source_inbox` key (default `~/Downloads`).
- **The install prompt reads as optional:** "Wiki folder (optional, press Enter to skip)"; empty
  means `~/wiki`. Session start warns the user when the root has files but is not a wiki.
- Core/extension split, phase 2: the work-tracking scripts (board, initiative gate, queue expiry,
  journal, log guard, status) moved to the add-on's `ext/worktrack/` payload and reach core only
  through `wikilib.STABLE_API` (via `worktracklib`). Core's defaults no longer list `initiatives/`
  or `open-asks/`; setup adds them to the wiki's own config. Core templates (`AGENTS.md`,
  `STATE.md`, `KNOWLEDGE.md`, rewritten under 800 words, `ROADMAP.md`, `wiki.config.json`) carry no
  work-tracking text; the add-on inserts marked sections. The `brief` skill moved to the add-on.
- `wiki-fm set` asks enabled extensions to validate an edit (new runner phase `fm-validate`): an
  extension may refuse the edit or add fields; keys you set win; a validator that fails is skipped
  with a note. Generated files are refreshed after the write (`--no-generate`; `--no-board` is an
  alias). `wiki-fm caps` and `backfill-next` are stubs pointing at `worktrack caps` /
  `worktrack backfill-next`.
- `wiki-vendor --install` removes engine files the previous install delivered and this one does
  not (unedited ones; an edited one is kept as `VENDOR-ORPHAN`). `vendor-check` also checks
  extension payloads (`EXT-MODIFIED`). Session start states the wiki root (`(wiki root: ...)`), which
  add-on skills use. `--force-core-only` records the choice (`extensions_declined`), so the
  warning and the refusal stop.
- **The lint runs in one interpreter.** `hooks/lint.sh` is a thin wrapper around `hooks/lint.py`,
  which runs every checker in-process (they stay standalone scripts) and replaces the shell's
  `sed` parsing with one rule table (`lint.py --rules` lists each counter's tier, budget and
  meaning). Output, gates and exit codes are unchanged; the summary gains `index-blurb`.
  Measured on a 368-page wiki on Windows, a full lint went from 10.6 s to 4.5 s and the commit
  gate (gate-only) runs in 0.9 s. A budgeted counter whose checker fails now fails the commit
  closed (it used to pass blind), and the gitignored-page gate uses the default content folders
  when the config sets none.
- **Session start runs in one interpreter.** `hooks/session-status.sh` is a thin wrapper around
  `hooks/session-status.py`, which runs the vendor check, the source re-check and the extension
  runner in-process. On Windows a core-only wiki starts in 0.7 s (was 2.3 s) and a 368-page
  wiki with an extension in 1.3 s (was 4.1 s). A session in a project with no wiki still starts
  no Python. The hook's output is always JSON (it no longer needs `jq`). A pull that times out
  now stops git's transport helper too (the whole process tree), not only git.
- Extension counters can be budgeted in `advisory_budgets` as `<extension>.<counter>`.
- `wiki.config.json` template slimmed to the keys a new wiki most often changes (every other key
  keeps its default, listed in `hooks/wikilib.py`).

- Core/extension split, phase 1 (`docs/plans/core-worktrack-split.md`): the lifecycle scripts
  (`pre-commit`, `lint.sh`, `auto-commit.sh`, `session-status.sh`) no longer name any work-tracking
  script. They call a new extension runner, `hooks/ext.py`, at fixed phases (`pre-commit-generate`,
  `check`, `stop-pre-commit`, `stop`, `session-end`, `session-context`). Work tracking (board,
  initiative gate, queue expiry, log guard, stale-initiative and aims nudges) runs as the
  `worktrack` extension, still shipped in core and always on, so behavior is unchanged; signals run
  as a built-in extension enabled by the `"signals"` config key. A wiki can register its own
  extension under `.wiki/ext/<name>/ext.json` and list it in `"extensions"`.
- An enabled extension whose check crashes, omits its summary line, lacks a script, or declares an
  `api` this core does not run fails the commit closed (`EXT-CRASH`, `EXT-MISSING`, `EXT-API`, with
  the fix). An older api a later core still supports runs with `EXT-API-DEPRECATED`. Removing the
  extension from `"extensions"` is the way out, never `--no-verify`.
- The log guard reads the session's transcript (and its subagents' transcripts) at Stop instead of
  a per-tool-call recorder. `wiki-vendor` now vendors the log guard and `hooks/ext/`.
- A failing daily expiry step is reported at session start from `<git-dir>/compendium/ext-<name>.err`
  (was `wiki-queue-expire.err`). The post-compaction capture pointer is generic; where to file asks
  comes from the worktrack extension.

### Removed

- **Transcription** (`skills/meeting-notes/scripts/transcribe-media.sh`, which needed ffmpeg and
  Apple-silicon `mlx_whisper`). meeting-notes takes a transcript you bring, such as a Teams or Zoom
  `.vtt`.

- The STATE.md Inbox soft-cap advisory (`inbox-check.py`, `inbox_soft_max_*`); the retired Inbox's
  tombstone rule stays in the worktrack gate.
- Both PostToolUse hooks, so no plugin hook runs on each Write/Edit/Bash call any more (measured at
  about 600 ms per call on Windows): `session-record.py` (replaced by the transcript read above) and
  `initiative-caps.py` (its checks already run in `wiki-fm set` and the commit gate).

### Added

- **OVERSIZE: a page that outgrew one subject.** A content page whose prose passes
  `page_max_words` (default 8000; 0 = off) is reported with the remedy (split by subject with
  merge-split, or move dated history to `archive/`). Table rows and code blocks are not prose, and
  a page that is mostly table is data, never flagged. Advisory, budget `oversize`. On the home wiki
  it names one page (a 17k-word status log), not the 21k-word catalogue.
- **Query: which page wins when pages disagree.** `wiki-query --trust <page>...` lists the
  pages most trustworthy first (current status, then tier, then not stale, then the later
  `generated`), the order OKF consumers such as okf-consume apply, and names a check that
  predates the page's last change ("verified ..., before its last change"). The query skill
  follows that order, says which page it followed, and never blends the two claims.
- **TYPE-DRIFT: two spellings of one type.** `note` / `notes`, `decision` / `decision-log`:
  per-type rules key on the exact string, so `type_requirements` keyed on `notes` never checked the
  10 home-wiki pages typed `note`. Lint names the rarer spelling and the one to keep (a declared
  type wins, else the commoner one), counted in pages: `type-drift:N`, advisory, budget
  `type_drift`. Plurals, case and separators; a bare head of a record type (`-log`, `-record`,
  `-entry`, `-page`, `-note`), not `concept` / `concept-map`.
- **NAV-ONLY: pages nothing cites.** The orphan gate is met by one index line, so it proves a page
  can be found, not that the pages about its subject point to it. Lint now counts content pages
  linked only from navigation (indexes, landmarks, journal, archive; a reflection log or a
  superseded page does not count as a citer either): `nav-only:N`, advisory, budget
  `nav_only` (none by default). The per-page line appears for pages a change writes, naming the
  pages it links to; `hooks/orphans.py` lists all. Wrap, ingest, meeting notes and query gain
  "Cite it where it belongs" (link the new page at the sentence that already covers its subject;
  never a bare "Related:" line); reflect takes up to 3 per pass (`--nav N`) and proposes the link
  at a quoted sentence or holds the page as standalone, and marks every nav-only page in its
  scope list. A nav-only page judged standalone leaves reflect's queue until its verification is
  older than `stale_days`. `wiki-commit` prints the note for the new pages it commits.
- **Reflect nudge by change** (`reflect_nudge_pages`, default 20; 0 turns it off): session start
  suggests reflect once that many content pages changed since the newest reflection log, or
  when it never ran. About 20-90 ms. The day-based `reflect_nudge_days` still works.
- **Contract drift is reported.** Session start and `wiki-vendor --install` (`VENDOR-CONTRACT`)
  name the rules of the current `AGENTS.md` template a wiki's own contract lacks, or say it has
  none; `wiki-setup`'s re-run adds them, keeping the owner's lines. Neither edits the file.
- **`worktrack issues`**: initiatives mirrored to GitHub issues, the wiki the source of truth.
  `--push [--apply]` creates missing issues (ref written back to `issues:`) and makes each hub's
  title, pinned status comment, `initiative` label and open/closed state match the page;
  `worktrack issues --enable` (per clone) runs it in the background after every commit that
  changes an initiative, through a new core `post-commit` extension phase (`hooks/post-commit`).
  It reads HEAD only and runs only in the main checkout; a receipt and a search guard against a
  second issue for one initiative. Issues someone else opened, a shared hub, an unreadable
  `issues:` and a body whose markers are not one clean pair are reported, never written;
  `legacy_markers` replaces another tool's block in place.
  A fetch caches drift, missing and unclaimed issues in the git dir for session start.
- `wiki lint --fix` (with `--dry-run`): adds the missing `index.md` row for an `UNINDEXED` page
  and stamps pages whose body changed. `wiki fm stamp <page>...` (and `wiki-fm stamp`) bumps
  `timestamp:` only when the body changed since HEAD, ignoring whitespace and frontmatter. `wiki fm`
  passes through to `wiki-fm`.
- `INDEX-BLURB` (advisory): a page whose title or description changed while its `index.md` row
  did not.
- A `Neighbors-Left: <page>[, ...]` (or `all`) commit trailer records a deliberate "leave it";
  the neighbor nudge then skips those linkers for that commit.
- `KNOWLEDGE.md` defines when a page is an initiative (an owned outcome with an end state that spans
  sessions) and what each status means; research for an initiative is an analysis, a part of one is
  a scope. The board flags a `planning` page with journal lines in the last
  `planning_active_days` (default 7) so a worked-on page gets set active.
- `initiative_schema.unranked_statuses`: statuses the board never ranks or calls stale, while their
  pages still resume in their repositories.
- Tools say why they stopped: `wiki-commit: refused, ...` when the gate holds a commit back and
  `wiki-commit: error: ...` otherwise; `lint: refused, ...` for a gate failure and `lint: error:
  ...` when lint itself could not run; `journal-append: error: ...` with the lock holder.

### Fixed

- `lint --fix` leaves a folded `synthesized_from` whose text ends in a comma, or whose entries the
  reader would split or merge differently, and the migrate verifier keeps a folded value's
  terminal comma, so a URL ending in a comma is no longer rewritten and verified (section 39).
- The DEADEND exemption for `external-pointer` needs a target (`resource`, or legacy
  `remote_url`); a type label alone no longer clears the budget (section 47).
- Tests clear inherited `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE` and the other repository
  overrides before any fixture git call, so a run cannot write to the caller's repository.
- SubagentStart resolves a relative wiki root once, before discovery and the runner.
- Install smoke expects every hook event `hooks.json` registers (four) and runs SubagentStart.
- `wiki lint` on Windows: lint.sh now runs under Git Bash (found beside `git`, or `WIKI_BASH`).
  A bare `bash` from Python resolved to WSL's `System32\bash.exe`, which could not see the path.
- Log guard: shell commands are split only on unquoted separators and heredoc bodies are kept
  apart, so a commit or `wiki-fm` mentioned inside a quoted string, a commit message or a
  heredoc is no longer work or a log; a commit after a heredoc or with a multi-line message is
  now work; a page write counts only when the segment's own command makes it (redirect, `sed -i`,
  copy, or a script that opens the page by name), so a python heredoc rewriting a page is a log
  and one that only links to a page is not.
- Queue expiry re-reads the queue before writing it and backs off (exit 3, retried later) when
  another session changed it during the run, instead of overwriting that edit; the queue is
  written atomically.
- Docs no longer say a wiki without work tracking "pays nothing" and that core "never names it":
  core's transition check names it and reads three folders at each Stop until it is removed.
- `lint.sh` fails closed with exit 2 when the advisory-budget check itself cannot run, instead
  of reporting the wiki over budget.

### Fixed

- Windows, first run on a real machine: scripts that import `wikilib` (and `wiki-query`, `wiki-links`,
  `user-turns.py`) write UTF-8 with LF however they are started, so a `→` no longer raises
  `UnicodeEncodeError` under cp1252. The launcher also sets `PYTHONUTF8=1` and
  `PYTHONDONTWRITEBYTECODE=1` (no `hooks/__pycache__/` dirtying the wiki; the scaffolded
  `.gitignore` ignores it too). Shell hooks and `wikilib` silence git's "LF will be replaced by CRLF"
  notices (`core.safecrlf=false` for their own git calls), so hook stdout stays clean on
  `core.autocrlf=true` hosts.
- Skills and the scaffolded contract run Python as `bash "<root>/hooks/wiki-python.sh" <script>`
  instead of a bare `python3`, which is the Microsoft Store stub on stock Windows. The log guard
  recognises `wiki-fm set` through the launcher.

## [0.1.0-pre.4] - 2026-11-30

### Added

- Windows support with Git for Windows (Git Bash) and Python 3.8+: `hooks/wiki-python.sh` finds a real
  interpreter (skipping the Microsoft Store `python3` stub) and strips CRLF from its output; hooks and
  the commit gate call Python through it. Not yet run on a Windows machine.

### Fixed

- Wiki-relative paths compare with forward slashes; hook input is read in bash, not with `select()`;
  scaffolded wikis get a `.gitattributes` that pins LF; `journal-append.sh` accepts a drive-letter root;
  `queue-expire.py` reports a failed journal append.

## [0.1.0-pre.3] - 2026-11-30

### Fixed

- `wiki-setup` escapes spaces in the `CLAUDE.md` import path; Claude Code skips an unescaped one.
- `INSTALL.md` writes `WIKI_ROOT` to `${ZDOTDIR:-$HOME}/.zshenv` for zsh.

## [0.1.0-pre.2] - 2026-11-30

### Added

- `INSTALL.md`: install steps an agent follows from GitHub for Claude Code and Codex.
- The wiki ships one agent contract, `AGENTS.md`. `wiki-setup` points Claude Code's `CLAUDE.md` at it with
  an `@` import and writes a marked copy into Codex's `AGENTS.md`.

### Fixed

- The contract matched the old `STATE.md` Inbox; it now uses the journal and `wiki-fm`, as the template does.
- `tests/new-user.sh` stops when a model session fails instead of reporting plugin failures.

## [0.1.0-pre.1] - 2026-11-30

### Added

- `tests/new-user.sh`: walks the README quick start with live Claude Code sessions (opt-in, spends
  tokens) and checks that no user-level file changed.
- README installs both harnesses from GitHub, with pin and update commands; a checkout is for
  contributors. Quick starts for Claude Code and Codex.

### Changed

- Fresh wikis gate orphan and unindexed pages (`advisory_budgets` in the template).
- `wiki-setup` appends its contract to the active config dir's `CLAUDE.md`, or `AGENTS.md` in Codex,
  and tells Codex users to export `WIKI_ROOT`.
- `wrap` names uncommitted pages it did not write and offers to commit them.

### Fixed

- Skills read the configured wiki root from `${user_config.WIKI_ROOT}`; the option never reaches the
  model's shell, so a configured root fell back to `~/wiki`.
- A page the auto-commit holds back now reaches the next session's model context, with a fix hint that
  matches the failure, instead of only a user-facing banner.

## Earlier unreleased work

### Added

- `wiki-query --detail` shows, per hit, the best-matching line with its number and heading, which
  fields matched which query words, and how many matches the limit left out; the default stdout stays
  one ranked row per hit. `--json` output; `--path` and `--since` filters (the later of the frontmatter
  date and the last git commit, also for a wiki in a repository subdirectory); `--backlinks PAGE`
  (links outside code, with each link's line under `--detail`); `--neighbors` adds pages linking to the
  hits. Ranking stems words (Porter2, Snowball 3.0.0, stdlib), drops stop words, joins hyphenated
  words, reads block-list tags and aliases, and credits a page whose title holds the query's words; an
  exact title or alias match reads the whole query, stop words included. `catalog.tsv` is written to a
  temporary file in the git directory (out of every `git add`) and renamed into place, and left alone
  when unchanged. Links in code spans and fences (CommonMark delimiters) are not links.
- `tests/search-eval`: a labelled retrieval eval (fixture wiki and 24 questions) run by `tests/run.sh`
  with recall@5 and MRR floors; `wiki-eval --query-tool`, `--min-mrr` and per-category scores.

- `brief` skill and `bin/wiki-brief-facts`: a read-only briefing on one initiative from its recorded
  position, its age against `next_stale_days`, journal lines and commits since, and each `repos:`
  repository's commits (found under `repos_root`). With no slug it resolves the initiative bound to the
  current repository, worktrees included.
- `scripts/check-no-org.sh` modes for what Git records: `--staged` (index blobs and paths), `--msg`
  (commit message), `--range` (each commit's message, paths and tree), and `--strict`, which fails on a
  missing, empty or invalid denylist. The denylist can live outside the repo (`git config
  llmwiki.orgDenylist`). Opt-in maintainer hooks in `scripts/maintainer-hooks/` run it at commit,
  commit-msg and push.
- `bin/wiki-scaffold`: the deterministic part of `wiki-setup` (create-only template copy, `.gitignore`
  rename, timestamp stamp, engine install), shared by the skill and the tests.
- `tests/install-smoke.sh`: installs from a local and a git-hosted marketplace into an isolated config
  dir, runs the installed hooks from a path with a space, and proves a new commit reaches the user.

- `vendor-check.py` compares each vendored file with the plugin's copy by content when the plugin is
  reachable (`CLAUDE_PLUGIN_ROOT` or `plugin_root` in `wiki.config.json`): `VENDOR-BEHIND` for a plugin
  change the wiki lacks, `VENDOR-AHEAD` for a local edit not upstream. Session start warns on either.
- `stale-source.py --due`: every page whose cited source changed after the page's
  `reviewed:`/`timestamp:`, cursor-free; surfaced at session start, by `wrap`, and in reflect's scope.
- `vocab-check.py`: `UNKNOWN-TYPE` against an optional `types` list and `UNCHECKABLE-ADDED` for
  free-text `synthesized_from` entries a change adds; budgets `unknown_type`,
  `uncheckable_sources_added`.
- Lint flags a `status:` outside OKF's `draft|stable|deprecated` (`PORT-STATUS`, budget `okf_status`).
- `PORT-HASH`, hard-gated: an unquoted frontmatter value cut at ` #`, or a list item starting `#`,
  which YAML reads as a comment (truncated value or null item).

### Changed

- `wiki-fm get` prints a block-list value (`repos:` written one item per line) as `[a, b]`; it printed
  nothing, so callers saw no binding.
- Hook commands quote `${CLAUDE_PLUGIN_ROOT}`; an install path with a space no longer breaks them.
- The Claude manifest drops `version` until the first release (each commit is a version), and the
  marketplace entry drops its duplicate. A fixed version that was never bumped meant hosted installs
  never received an update.
- Log guard: reports through Stop `additionalContext` on a clean exit, so Claude continues and the
  transcript shows Stop hook feedback instead of a hook error. A commit-gate block (exit 2) still
  carries the guard's reason on stderr.
- auto-commit: a page the commit gate names after the hook's own check (the tree moved, or the
  engines differed) is held back and the rest commits; only the session that wrote it is told, and
  a failure naming no page is still reported. Every hold, block and failure is appended to
  `.git/compendium/auto-commit.log`.
- pre-commit runs the lint engine named by `WIKI_LINT_HOOKS` when set; auto-commit passes its own,
  so its check and the commit gate cannot disagree while a vendored copy lags the plugin.
- Signal pages use `stage:` instead of `status:`, which OKF reserves.
- `synthesized_from` is parsed by `wikilib.fm_sources` everywhere: folded scalars, quoted commas
  and comma-separated paths no longer read as one bogus path, and a bare word is free text.

- Tiers on the board (`initiative_schema.kind_tier`, `tier_labels`; off by default): rows group by
  tier first, so a lower tier always outranks a higher one, and `priority` orders within a tier.
- Dated owner queue (`queue_dated`): bullets in `open-asks/<owner>.md` must start
  `- [ ] YYYY-MM-DD · <source> · `; the gate refuses others, and the board header shows the oldest age.
- `hooks/queue-expire.py`: archives queue bullets without asking, at most once a day from the Stop
  hook. Checked bullets go; others' asks go only when every owner initiative (linked after the last
  `→`) is done; `queue_self_label` bullets also go when owners are parked or the bullet's date is
  older than `queue_self_expire_days`. Each run is its own commit to `archive/<YYYY-MM>.md` plus a
  journal line; it skips when those files have pending edits and rolls back a refused commit.
- SessionStart reads its input: after a compaction, or a `/clear` (the transcript that ran it), it
  points the agent at the earlier transcript and `hooks/user-turns.py`, which prints the user's typed
  turns, so anything asked for only in chat gets filed.
- Log guard (`log_guard` config, off by default): a PostToolUse recorder (`hooks/session-record.py`)
  notes each session's work events (a commit or PR command run outside the wiki; optionally any file
  write outside it) and log events (a write under `initiatives/` or `journal/`, `wiki-fm set`,
  `journal-append`). At Stop, `hooks/log-guard.py` blocks once, through the auto-commit hook's exit,
  when work followed the last log event, naming the work and the two ways to record it. A
  continuation never re-evaluates, so a stop chain blocks at most once. Subagent tool calls arrive
  on the parent session, so delegated work and delegated logging both count.
- Transition rules in `initiative_schema`: `required_at_status` (`{"done": ["verify"]}`) fails a
  page that reaches a status without the field, or that had it and drops it; pages already in the
  status without it are grandfathered. `active_max` fails a page becoming `active` when the active
  count would exceed the cap, and the board header shows `active N/M`. Both are judged against HEAD
  (staged renames followed) by the commit gate, at the edit by `initiative-caps.py`, and against the
  on-disk page by `wiki-fm set`.
- `missed-links.py --delta` and the `missed_links_added` budget: the commit gate can refuse a page
  that newly names a wiki page without linking it, judged per changed page against HEAD, so the
  author hears it and a wiki-wide total never blocks someone else's commit.
- The auto-commit hook attributes every gate line that names a page (schema, hard checks, budgeted
  counters) to the session that wrote the page, not only the initiative schema; a failed budget now
  prints the offending lines, in gate-only mode too.
- Standing aims (`aims` config: file and heading): append-only `aim:<slug>` lines checked for
  grammar, dates and a carrier that is an initiative page at commit; session start names aims whose
  carrier is done or parked or whose review is overdue; the `reflect` skill reviews them against the
  board.
- `templates/scope.md`: a sub-item template (problem, files and interfaces, out of scope, automated
  check, manual check with the setup command, done when).
- OKF v0.2 export: `wiki-okf export` synthesizes `generated`, `verified`, `sources`, `status` and
  offset-bearing timestamps from what pages already carry (config `okf.generated_by`,
  `okf.verifier`), stamps `okf_version: "0.2"`, and the validator accepts any `X.Y` version, rejects
  a `status` outside the spec enum, a timestamp without an offset, and an `Attested Computation`
  without `runtime`. An author's own `status` outside the enum is exported as `wiki_status`.
- The commit gate reads the index being committed (`WIKI_CHECK_INDEX=1`): `wikilib.read` serves
  tracked pages from a one-shot `git cat-file --batch` of the index, so lint-core and graph-check
  judge what the commit contains and another session's uncommitted page can no longer fail it.
- Session start resumes the initiative bound to the directory: `board.py --repo NAME` prints a
  resume block for every initiative whose `repos:` lists NAME (rank, status, `next`, `verify`,
  waiting state, open `### scope · status` headings, page path), whether or not it is waiting on
  someone; the old one-line pointer remains only when no initiative lists the repo, and says so.
  `session-status.sh` resolves a linked worktree to its main repository's name.
- The log-guard recorder tokenizes each shell segment: a commit string inside a grep is not work,
  `git -C <dir> commit` is judged by `<dir>`, a `cd` earlier in the command moves later segments,
  "nothing to commit" and interrupted calls are not work, a log command whose output carries its
  own error prefix is not a log, and an edit to an index page is not a log.

- Optional initiative `verify` field: how to tell `next` is done. Capped by `verify_max_words`
  like `next`, checked by the commit gate and `wiki-fm`, and shown on the board row after `next`.
- Board period auto-derivation: optional `cycle_source` config (glob of per-period markdown
  files, start/end frontmatter fields, label from file name) sets the board's current period and end
  date at generation time; `current_cycle`/`cycle_ends` remain the fallback, and the header names
  which source was used. A missing or unsynced source degrades to the fallback with a visible note.
- Shared Claude Code and Codex plugin/skill discovery.
- Model-neutral `wiki` CLI, deterministic lint/search, retrieval evaluation, and OKF export validation.
- Immutable source staging with SHA-256 provenance and an explicit untrusted-content policy.
- Hub-and-spoke pointer pages, configurable advisory budgets, and serialized lifecycle writes.
- `meeting-notes` companion sources: extract text and screenshots from a note app entry or an
  exported HTML note captured alongside a transcript, keeping each image marker where it sat in the
  text and writing a readable downscaled copy (`skills/meeting-notes/scripts/extract-companion.py`).

- `bin/wiki-fm`: get and set frontmatter fields. `set` validates the whole edit against
  `initiative_schema` (the commit gate's own rules, now shared as `wikilib.initiative_issues`),
  refuses it with the word count or allowed values, re-reads before an atomic write, bumps
  `timestamp`, and regenerates the board.

### Changed

- The Stop hook attributes an initiative-gate failure before committing. The session whose
  transcript wrote a failing page gets exit 2 once with the failing lines; any other session
  commits everything else, holds the failing pages back, and stays quiet. The pre-commit gate
  judges the staged version of each page (`WIKI_CHECK_INDEX=1`) so a held page does not block.
- `bin/wiki-commit`: commits named paths (or `--all`) through a private index and retries on
  a moved HEAD, so parallel sessions stop committing or unstaging each other's staging. The
  Stop hook commits through it. `agent_commit_guard` (opt-in; `agent_env_vars`, default
  `CLAUDECODE`) makes pre-commit refuse a bare `git commit` from an agent shell.
- Lint history moved to `<git-dir>/compendium/lint-history.tsv`: machine-local, never staged, so
  a commit no longer leaves its own history line dirty. `session-status` reads either location.
- `board.py --write` leaves `STATE.md` alone when only the generated-at stamp would change.
- Auto-commits lint in gate-only mode (`WIKI_LINT_GATE_ONLY=1`): only the checks that can fail
  the commit run, plus any advisory checker a configured budget gates. It prints only failing
  lines and writes no history line. Deliberate commits still run the full lint.
- The edit-time cap hook also runs after Bash calls, checking every `initiatives/` page the
  command visibly writes (`wikilib.bash_writes`, shared with the Stop hook's attribution).
- The personal ask queue is configurable: `initiative_schema.owner` names the `waiting_on`
  value and the `open-asks/<owner>.md` file, `owner_label` the board heading. Default `owner`.
- `frontmatter_value` reads the whole frontmatter block instead of its first 1200 characters,
  so a key below a long flow list is no longer read as absent.

- `wanted-pages` honors `wanted_exempt_dirs`. A dated log entry records what happened; it is not
  where the wiki declares a page worth writing, so `[[...]]` there is prose syntax, not a marker.
- Network push is now opt-in (`auto_push: false` by default).
- The project describes working trees as OKF-aligned and exported bundles as the interchange boundary.
