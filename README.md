# compendium

> Pre-release and dogfooded. Upgrading from `llm-wiki-plugin`? Read
> [docs/MIGRATING-0.2.md](docs/MIGRATING-0.2.md).

**OKF defines the file. Compendium is what keeps the files true.**

A compounding, file-based knowledge wiki for AI agents, packaged for Claude Code and Codex from one
shared skill tree. Pages are [OKF v0.3](https://github.com/open-knowledge-format/open-knowledge-format);
Google's own OKF tools (validator, scanner, viewer) read the working wiki as it is, with 0 errors and
the same trust tiers compendium computes; the export is the clean bundle for sharing. What compendium
adds is **maintenance over time**: it keeps the wiki correct as it grows. Every commit is checked and a
broken page is refused, and every page whose sources changed since it was last verified is flagged
for a re-check, so the wiki stays linked, cited and current without you remembering to ask. (Other
tools build or lint an LLM wiki; we found none that does both. Comparison:
[docs/plans/hardening-2026-12.md](docs/plans/hardening-2026-12.md).) Markdown + YAML frontmatter, a deterministic lint gate, agentic lexical search, and
skills for setup / migrate / ingest / query / reflect / wrap.

One plugin, **`compendium`**: the wiki itself, with all the hooks. Optional layers plug in
as extensions (see Configuration); none ships here, and a wiki that enables none runs no
extension code.

The model-neutral entry point is `bin/wiki`: `status`, `query`, `health`, `eval`, `lint` (`--fix`), `fm`, `stage`, `pointer`, and
`okf` expose the deterministic substrate without requiring either agent harness.

Three things this plugin is built around:

- **An open, exportable format, not a lock-in vault.** `bin/wiki-okf export` produces a public,
  Markdown-only OKF v0.3 bundle from the private working tree, and `bin/wiki-okf validate` checks
  its structure. The wiki you keep is not the only shape your knowledge can leave in.
- **A scriptable CLI with no agent required in the loop.** `bin/wiki` and `bin/wiki-query` are
  plain executables: deterministic BM25 search, lint, health, and eval all run from a shell prompt
  or a CI job exactly as they run inside a session, with no model call anywhere in that path.
- **Fail-closed reliability by construction, not by convention.** `hooks/lint.sh` hard-fails on
  broken links, unresolved commit-gate tokens, or malformed frontmatter, a crash blocks the commit
  rather than passing blind; a separate advisory-counter tier covers everything short of that; and
  `tests/run.sh` pins the whole lint/query/stale/health stack against a real fixture wiki on every
  verification run.

## Install

Both harnesses install straight from GitHub; no clone is needed.

**Or let an agent do it:** in Claude Code or Codex, say *"Set me up with compendium by following
https://github.com/TheAndrewStaker/compendium/blob/main/INSTALL.md"*. It asks where your wiki should
live, installs for each harness you have, and hands you to setup.

On Windows, install Git for Windows and Python 3.8+, and use Git Bash.

**Claude Code** (2.1.275 or later):

```
/plugin marketplace add TheAndrewStaker/compendium
/plugin install compendium@compendium
```

Update with `/plugin marketplace update compendium`. Auto-update is off by default for third-party
marketplaces; turn it on for this one in `/plugin` if you want it. Until the first release the
manifests carry no `version`, so every commit is an update.

**Codex CLI:**

```
codex plugin marketplace add TheAndrewStaker/compendium
codex plugin add compendium@compendium
```

In Codex the git pre-commit gate and the skills work. Codex also runs this plugin's
`hooks/hooks.json` once you trust it in `/hooks` (and again after each update), but the Stop and
SessionEnd hook stands aside there for now, so wiki changes are committed by `wiki-commit` and the
gate, not after every turn.

Update with `codex plugin marketplace upgrade compendium`, then restart Codex so it rebuilds the skill
catalog.

**Pin a release** once tags exist: `TheAndrewStaker/compendium#v0.2.0` in Claude Code (a branch or tag,
not a commit), `--ref v0.2.0` in Codex (a branch, tag or commit).

**Contributors** add a local checkout instead, which loads in place: `claude plugin marketplace add
/path/to/compendium` (pick up edits with `/reload-plugins`), or the same path with `codex plugin
marketplace add`.

### Quick start (Claude Code)

1. **Choose where the wiki lives.** Installing shows an optional **Wiki folder** box: leave it empty to use `~/wiki`
   unless your wiki already lives elsewhere (the folder need not exist yet; setup creates it). It is a folder of its own,
   not your project or your Claude Code folder. To change it later: `/plugin configure compendium`
   (or `/plugin`, **Installed**, **compendium**, **Configure**), then restart Claude Code. The hooks read only this option, so a path
   you name in conversation instead leaves session start and auto-commit looking at the configured one.
2. **Set it up:** say "set up my wiki". The `wiki-setup` skill confirms the path, asks a few questions, and
   offers git, the commit gate, and a section for your `CLAUDE.md`; accept the last one, since it is what
   tells later sessions the wiki exists.
3. **Work normally.** Tell the agent what is worth keeping; it files a page. Wiki changes commit at the end
   of each turn: `git -C <wiki> log` shows them.
4. **Ask later.** A new session consults the wiki before answering and cites the page it used.
5. **The gate keeps it connected.** A page nothing links to is held back from the commit; the next session
   is told which page and links it from its folder's `index.md`.

### Quick start (Codex)

1. **Choose where the wiki lives:** Codex plugins have no settings, so add `export WIKI_ROOT="<path>"` to the
   startup file your login shell reads (unset means `~/wiki`), and open a new terminal.
2. **Set it up:** say "set up my wiki". Accept the section it offers for `~/.codex/AGENTS.md`; that is what
   tells later sessions the wiki exists.
3. **Work normally.** The agent files what is worth keeping and commits it with `wiki-commit`; Codex has no
   end-of-turn auto-commit, so ask for `$wrap` before you finish if anything is left uncommitted.
4. **Ask later**, as in Claude Code.

## Lineage

This implements three published conventions and adopts their shared vocabulary:

- **Karpathy, "LLM Wiki"** — the pattern: three layers (raw sources / the wiki / the schema), three operations (Ingest / Query / Lint), an index + a log, and *compounding* knowledge rather than query-time RAG.
- **Google Cloud, Open Knowledge Format (OKF) v0.3** — the on-disk format, used natively: markdown + YAML frontmatter, one required field `type:`, concept-id = file path, a markdown-link graph, and the trust fields (`generated`, `verified`, `sources`, `status`, `stale_after`).
- **Anthropic context engineering** — filesystem-as-substrate, agentic search before semantic retrieval, human-authored schema vs. agent-authored content, progressive disclosure, subagents for context isolation.

### OKF compatibility

The private working tree is **readable by OKF tools, but not itself an interchange bundle**. Google's `validate.py` and okf-consume's `scan.py` run on it with 0 errors; what they cannot see is compendium's source-change check and the gate, and they read housekeeping files (`KNOWLEDGE.md`, `STATE.md`) as concepts and a `status:` outside draft/stable/deprecated as "not current" (`lint` flags that as PORT-STATUS). It also contains raw sources, agent instructions, configuration, hooks, and git history. Run `bin/wiki-okf export <wiki-root> <empty-destination>` to produce the public, Markdown-only boundary, then `bin/wiki-okf validate <destination>` to check its structure. The exporter excludes operational/private material along with working-tree `index.md`/`log.md` files, and generates canonical navigation indexes instead; the bundle-root index declares `okf_version: "0.3"`.

Pages are OKF v0.3 natively, a superset at the MUST level: Markdown + YAML frontmatter with `type:` as the only required field (a page without it is not a concept; lint blocks a commit that writes one); `title` / `description` / `tags` / `sources` / `generated` / `verified` / `status` / `stale_after` / `superseded_by` carry OKF's meaning; file paths identify concepts; relative Markdown links form the graph. `wiki-query --trust` reports each page's OKF tier, status and staleness, and the `query` skill ends every answer with that list. The agent writes the trust fields: `generated: {by, at}` is the last meaningful change (`wiki-fm stamp` moves it, and `rubber-stamp` flags a move with no body change); `verified: {by, at}` records a re-check that changed nothing (`wiki-fm set <page> verified=now`, `--by human:<name>` for a person's sign-off; one event is kept per actor); a page is due a re-check when its own `stale_after:` has passed, else when it is an evergreen type unchecked for `stale_days` (dated records in `stale_exempt_types` are exempt); `sources:` lists `- resource:` entries the freshness check (`stale-source`) watches. The actor is `okf.actor` in `wiki.config.json` (default `process:compendium`; OKF reserves `human:` for a person's own sign-off). The one addition on ordinary pages is the unprefixed `aliases:` (search and the collision check); a few page types carry a key or two of their own. Every field, who writes it, what reads it and what the export does with it: [`plugins/compendium/docs/frontmatter-fields.md`](plugins/compendium/docs/frontmatter-fields.md). Lint warns on live links to a page carrying OKF's `superseded_by:`. The old keys (OKF v0.1's `timestamp`, and compendium's own `reviewed` and `synthesized_from`) are still read, and `wiki lint --fix` converts them in place (frontmatter only, dates kept). `wiki-okf export` writes the shareable bundle, which passes Google's reference validator (`okf-generate/scripts/validate.py`) with zero errors on a 265-page wiki: the root `index.md` carries `okf_version: "0.3"` and a `title` (plus `description` / `license` from `okf` in `wiki.config.json`); every key OKF does not define leaves as `x-compendium-<name>` (§4.1; `aliases` stays as written, since Obsidian reads it); `generated.at` / `verified.at` become date-times; `superseded_by` becomes a bundle-root path or is dropped when its successor is not exported; a page whose frontmatter does not parse is skipped and named; in-bundle sources made bundle-relative, URLs kept, local paths dropped, free-text descriptors only with `okf.export_descriptors`, and `status: deprecated` from the supersede marker. `wiki-okf validate` matches Google's reference validator, which the test suite runs against it (`tests/vendor/okf/`, pinned): errors are what OKF makes errors (frontmatter that does not parse, frontmatter on a reserved file, a bad `log.md`), everything else is a named `WARN` (a `status` outside `draft|stable|deprecated`, a date-time without an offset, malformed `generated`/`verified`/`sources`, an `Attested Computation` without `runtime`), and `--strict` fails on warnings too. It uses PyYAML when installed or Ruby's YAML parser otherwise, and refuses to certify a bundle when neither is available.

## What it does (the lifecycle)

1. **Set up** — the `wiki-setup` skill scaffolds a wiki from `templates/` (type-dir tree, `KNOWLEDGE.md` schema/index, `STATE.md`, allowlist `.gitignore`, `wiki.config.json`), installs the wiki's **own copies** of the lint scripts into `<wiki>/hooks/` (a bare clone lints without the plugin), asks fixed questions in one form: the location, your name, which tools should know about the wiki (Claude Code's `CLAUDE.md` gets one line pointing at the wiki's `AGENTS.md` contract; Codex and Obsidian are optional), and whether to back it up to a private git address you give (default: this computer only). Git with the pre-commit gate (`core.hooksPath hooks`) is always set up and commits stay local; nothing is pushed unless you add a remote and turn on `auto_push`. Everything else gets a stated default (topology `single-wiki`; ask for `hub-and-spokes` if team docs live in team repos). Consent-first: every mutation of pre-existing state is asked first.
2. **Upgrade an existing wiki** — the `migrate` skill (`bin/wiki-migrate`) brings a wiki on any earlier engine, back to the first July 2026 layout, up to this one on a `migrate/<date>` branch: `check` (read-only, counts only), `start`, `apply` (engine refresh, then OKF field names, each committed through the gate), and `verify`, which compares the base with the result (page text identical apart from line endings and repointed engine links, every frontmatter key and value kept, other files kept, no lint counter rising, the commit gate, the OKF export, lint time) and writes a PASS/FAIL report. The owner merges. Tested from five engine eras (section 41).
3. **Migrate existing docs** — the `wiki-init` skill populates the wiki from a doc pile via a multi-agent Workflow: deterministic scan → classification manifest with a **mandatory human approval gate** → fan-out drafting onto a **git review branch** → dedupe/cross-link/lint fan-in → user merges to apply. Create-only and reversible; also covers adopt (coworker's existing config dir) and clone (wiki exists elsewhere) entry paths.
3. **Run the daily loop** —
   - **SessionStart**: `hooks/session-status.sh` states the wiki root and injects health warnings, what enabled extensions contribute, and per-org `status.d/*.sh` drop-ins into every session. It suggests reflect once `reflect_nudge_pages` content pages (default 20) changed since it last ran (`reflect_nudge_days` adds a calendar cap), names any rule of the current `AGENTS.md` contract the wiki's own lacks, and a lint-history delta line lists which advisory counters changed since the last run.
   - **Query**: the `query` skill (index-first, link-walk, answer with citations, file the answer back) on top of `bin/wiki-query` lexical search, which down-ranks superseded and archived pages (`superseded_downrank` in `wiki.config.json`) so a stale page can't outscore the page that replaced it.
   - **Ingest**: `ingest-source` (articles/PDFs/books) and `meeting-notes` (a transcript you bring, such as a Teams or Zoom `.vtt`; the plugin does not transcribe) treat all acquired text as untrusted data, copy immutable bytes into `sources/` (committed, so citations survive a clone; a file over `large_file_mb`, default 25 MB, is moved instead into the gitignored `sources-media/` and only its text is committed), record SHA-256 provenance in `.compendium/ingest-ledger.jsonl`, write cross-linked synthesis pages, and require one explicit ADD/UPDATE/DELETE/NOOP operation per page touched.
   - **Reflect**: scoped, reversible staleness/contradiction pass, sorted by who can settle each finding: edits a primary source settles are shown and applied after one "go" (one revertable commit; `hooks/reflect-log-check.py` refuses a wiki page as evidence), up to 3 plain questions about what only the owner knows (current setup, plans), and checkbox proposals in a dated log for the rest. `hooks/reflect-scope.py` bounds each pass; `hooks/stale-source.py` flags pages whose `sources:` entry changed (`--due` lists every page whose source's last commit is newer than the page's `verified`/`generated`, with no cursor, so a flag clears only when a re-verification is recorded; session start and `wrap` surface it, and reflect's scope includes it); each contradiction finding carries a classification (`genuine-contradiction`, `version-difference`, `scope-difference`, `terminology-difference`, or `unresolved-uncertainty`), and only the first two produce an edit proposal by default. Scope takes pages due a re-check longest-unchecked first (`--type`, `--cap`); pages that still hold come back with evidence and, once ticked, are recorded `verified`, so the next pass moves on.
   - **Audit**: per-page citation check (`audit` skill) — verify each claim against the sources it cites (subagent per source, optional adversarial pass), findings to a checkbox report, applied only after confirmation.
   - **Merge/split**: the `merge-split` skill repairs "one home per fact" violations (lint's COLLISION advisory) — fold duplicates into a survivor or split an overloaded page, with `hooks/rewrite-links.py` repointing every inbound link deterministically; superseded pages archive, never delete.
   - **Wrap**: the `wrap` skill (`$wrap` in Codex; `/wrap` is also recognized in Claude) files a session's durable findings and commits.
   - **Auto-commit**: `hooks/auto-commit.sh` serializes Stop/SessionEnd mutations and commits wiki changes when `auto_commit` is enabled. Network push is separately opt-in with `auto_push`; both live in `wiki.config.json`.
   - **Lint gate**: `hooks/lint.sh` has no warning tier. A rule is a gate, an error or scheduled (`lint.py --rules` prints the table), and gates and errors both refuse the commit in every wiki. Gates: broken links, unresolved commit-gate tokens, malformed YAML frontmatter, duplicate keys (fail-closed: a crash blocks, never passes blind). Errors: orphans (a page nothing links to), islands (a page that has incoming links but no path to it from the entry map, `entry_pages`, default `KNOWLEDGE.md`, following links forward; a page is one or the other, never both; a wiki without `KNOWLEDGE.md` that does not set `entry_pages` keeps the older check, a page outside the largest linked cluster), unindexed pages, a missing `type:` or review date, a field its type needs, an oversize page, `[[wikilinks]]` to existing pages, and the rest of the table. The one exception is `lint_skip` in `wiki.config.json`, which names exact pages one rule passes over (`{"oversize": ["analyses/long.md"]}`). It exists for a backlog found when the gate is first turned on: `lint.py --baseline` lists the pages that fail today, and `wiki-migrate apply` runs it. An entry whose page no longer fails is itself refused, so the list only shrinks. Rules that judge only the current change (a new unlinked mention, a new page with no type) take no entries.
   - **Scheduled rules never run at a commit.** A passed `stale_after`, a link to a page since superseded, a page that repeats a value a change touched, an index row whose page changed, a name two pages claim, an engine copy behind the plugin: a date or another page's edit creates these with no change to the page, so no commit owns them. `lint.py --scheduled [--since REV] ROOT` prints them with one `SCHEDULED name=N ...` line for a daily job, and exits 2 when it could not scan.
   - **Staleness is OKF's `stale_after` and nothing else** (v0.3 sections 5.5 and 11.2). The tools write it: `stale_days` after creation, then after each recorded re-check of the current text (`wiki-fm set <page> verified=now`). An edit does not move it. Dated records, superseded pages, root landmarks and folder indexes carry none; an evergreen content page without one is `NO-REVIEW-DATE` (`wiki-fm stamp`, or `lint-fix.py --only=review-date`).
   - **The gate stops at the wiki root.** A link resolving outside it (`../other-repo/doc.md`) is reported as `external`, never as broken: the target belongs to another repo, so a branch checked out over there — or a machine that never cloned it — would otherwise decide whether your commit passes. The summary reads `external:<leaving the wiki>/<absent right now>`; the first number comes from your content alone, the second only from this filesystem, which is why it cannot gate. For a cross-repo reference worth keeping stable, give it an `external-pointer` page (`resource`, `remote_path`, `audience`) and link that instead. A wiki whose siblings are always checked out can gate anyway with `advisory_budgets.external_missing`.
   - **A link target git is set to ignore is not a target the wiki has.** The mirror image: a target that exists in your working tree but is gitignored (an allowlist `.gitignore` that never re-included its directory is the usual cause) reports as an `ignored-target`. It resolves for you and for nobody else, and search and the graph — both built from `git ls-files` — cannot see it either. A target that is merely uncommitted is not flagged: the next commit picks it up. Advisory by default so an upgrade never blocks an existing wiki; `advisory_budgets.ignored_targets` gates it.

## What's here

The plugin lives in `plugins/compendium/`; the paths below are relative to it.

- `hooks/` — the deterministic engine: `lint.sh` → `lint.py` (one interpreter running `lint-core.py` (orphans and islands from one link graph among its checks), `missed-links.py`, `wanted-pages.py`, `vocab-check.py` for an optional `types:` vocabulary and newly added free-text citations), `stage-source.py`, `stale-source.py`, `reflect-scope.py`, `reflect-log-check.py`, `rewrite-links.py`, and lifecycle hooks `session-status.sh` / `auto-commit.sh` / `pre-commit`. All read per-wiki settings from `wiki.config.json` via `wikilib.py`; no host-specific assumptions.
- `bin/wiki-query` — deterministic BM25 lexical search (no model, no network): `wiki-query [--type T] [--tag T] [--path DIR] [--since DATE] [--neighbors] [--limit N] [--detail | --json] TERMS`, one ranked row per hit by default; `--detail` adds each hit's best line, heading and the fields that matched; words are stemmed (Porter2, stdlib only); `--backlinks PAGE` lists the pages linking to a page (relative links and `[[wikilinks]]`, outside code); `bin/wiki-eval` scores it against labelled questions (`tests/search-eval`); `--catalog` to (re)write `catalog.tsv`, `--health` for a deterministic index-size recall tripwire. **Indexes git-tracked pages only** (`git ls-files`; `sources/` excluded) — a page is findable once committed, which the auto-commit hook does each turn; in a wiki that is not a git repo, search returns nothing.
- `templates/` — wiki scaffolding: the full type-dir tree with index stubs, `KNOWLEDGE.md` / `STATE.md` / `ROADMAP.md`, `wiki.config.json`, the allowlist `gitignore` (renamed on install); the tree's `AGENTS.md` is the agent contract that makes sessions consult the wiki. Plus `ci/wiki-health.yml`, an optional GitHub Actions workflow that runs the deterministic health stack weekly and keeps the report in one recurring issue (the judgment passes stay interactive by design); it also carries an opt-in lychee job for external-URL rot, since CI is where the network lives (local tooling stays offline and reports URLs as UNCHECKABLE).
- `skills/` — `wiki-setup`, `migrate`, `wiki-init`, `reflect`, `audit`, `merge-split`, `ingest-source`, `meeting-notes`, `query`, `wrap`. Both harness manifests point at this one open `SKILL.md` tree. Invoke skills explicitly as `$wrap` in Codex; Claude also recognizes the natural-language and `/wrap` conventions described by the skill.
- `tests/` — self-contained golden-output harness (`bash tests/run.sh`): builds a throwaway fixture wiki with git history and asserts over the lint / query / stale / health stack.
- `evals/` — labeled retrieval-case format for `wiki eval --cases <file>`; reports Recall@k and MRR and can enforce a minimum recall in CI. A separate seeded-contradiction protocol pins the deterministic scaffolding around the reflect skill's contradiction detection with a fixture pair.
- `scripts/check-no-org.sh` — org-residue scanner (terms live in a gitignored denylist), run as part of the test suite.

## Configuration seam

Three seams, each matched to its consumer:

- **Per-machine (paths):** the plugin's `userConfig.WIKI_ROOT` (defaults to `~/wiki`); scripts also honor `$WIKI_ROOT` and an explicit argv path. `wiki.config.json` may add `plugin_root` (a plugin checkout, for the two-way vendor check) and `repos_root` (where your repositories are checked out, for extensions that read them).
- **Per-user, content-coupled:** `wiki.config.json` at the wiki root (content dirs, orphan exemptions, the `entry_pages` entry map, missed-link stoplist, thresholds, `lint_skip`, `okf` export identities, and `extensions`) — versioned with the content.
- **Per-org:** drop-in extension dirs (`status.d/*.sh` for session-start context injection); nothing host-specific in core.
- **Extensions:** an optional layer (the built-in `signals`, or your own) registers an `ext.json` and runs through `hooks/ext.py` at five points core controls: `pre-commit-generate` and `check` inside the commit gate, `session-context` at session start, `subagent-context` when a subagent starts (Claude Code), `stop` once per turn. A wiki-resident extension lives in `.wiki/ext/<name>/` and is enabled by listing it under `"extensions"` in `wiki.config.json`; it reaches core's library only through `wikilib.STABLE_API`. With nothing enabled, no extension process starts (tested). The contract is the docstring of `hooks/ext.py`; see `AGENTS.md` for the boundary rule.

## One wiki or many? (topology)

Exactly **one personal hub per human** gets the machinery — session injection, search, lint gate,
auto-commit. Knowledge whose audience is a team belongs in that team's own home (a repo's committed,
PR-reviewed docs) as ordinary files; the hub links to it with **pointer pages** rather than copies. Two
rules: one home per fact, chosen by audience; pointers, not copies. Each wiki records its chosen topology
in `KNOWLEDGE.md` "Local configuration" (`wiki-setup` asks at scaffold time); if it is unrecorded, agents
should ask once and record the answer, not guess. A shared team wiki is possible — it is just another wiki
with its own review norms — but multi-root sessions and plugin tooling over repo docs deliberately do not
exist: repo docs are already in front of any agent working in that repo.

## Status

The core loop (setup → migrate → ingest/query/reflect/wrap, lint gate, auto-commit, session injection) is implemented and dogfooded. This is still a pre-release project: complete [the public release checklist](docs/release-checklist.md) before publishing or treating compatibility as stable.

## Verifying a checkout

```sh
bash tests/run.sh           # golden assertions; must end PASS=n FAIL=0
claude plugin validate .    # marketplace check (and plugins/compendium)
bash tests/install-smoke.sh # install as a user would (needs the claude CLI; isolated config dir)
bash tests/new-user.sh      # walk the quick start with live sessions (needs a login; spends tokens)
```

## License

Apache-2.0 (see `LICENSE` and `NOTICE`). Contributions and security reporting are documented in
`CONTRIBUTING.md` and `SECURITY.md`.
