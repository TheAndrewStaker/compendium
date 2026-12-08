# Hardening plan, December 2026 (living)

Tracked recommendations from the 2026-12-04 review: session-end capture, hook budgets across
harnesses, the extension seam after the core-only split, and the 2026-12-07 presentation. Each
item has a status: **done**, **approved**, **proposed** (needs the owner's call), **optional**.
Timing is the owner's call; this file judges objective merit only.
Update this file in the same change that moves an item.

## Measurements behind the decisions (2026-12-04, Windows, home wiki clone: 259 pages)

| What | Result |
|---|---|
| Work-tracking extension steps, each (board, initiative-check, queue-expire, log-guard, status) | 0.06-0.29 s (median 0.06-0.11 s) |
| Core lint, the commit gate | **5.7 s median, 7.9 s max** |
| Stop hook, clean / with an edit | 0.43 s / 4.2 s |
| SessionStart | 1.7 s |
| Near-duplicate pages (same folder, title/slug token overlap >= 0.34) | 3 pairs, all supersede pairs that link each other |
| Lint: collisions / orphans / missed links / unindexed | 0 / 0 / 0 / 0 |
| Lint: stale pages | **118 of 259 (46%)**; drift 11; stale pointers 4; islands 2 |

Remeasured with the current core engine (commit 1a1d5ea), work tracking unlisted, 272 pages:

| What | Result |
|---|---|
| Stop hook, clean / with an edit (gate + commit + push) | **0.31 s / 2.9 s** (was 0.43 / 4.2) |
| SessionStart | 1.7 s median (2.6 s max) |
| Full lint | 4.6 s |
| After 48f9acd (missed-links fix), 272 pages | full lint **1.4 s**; Stop with an edit **1.5 s**, clean 0.25 s; SessionStart 1.4 s (reflect nudge adds 20-90 ms) |
| Engine refresh with `worktrack` still listed | **every commit refused** (item 7a) |
| STALE today | 118: concept 56, decision-log 23, analysis 13, note 8, entity 6, reference 6, other 6 |
| STALE exempting analysis/decision/note types | 95 (the wiki's `decision-log` type is not in that list) |
| ... also exempting `decision-log` | 72 |
| Stale page ages | all 121-153 days: one cohort written in July crossed 120 days together |
| Pages using OKF `stale_after` | 0 |

Reading: duplication is not the problem in this wiki; staleness is, and about 40% of the stale
count is noise from a calendar rule that flags dated records (item 5a). The extension steps are cheap;
core lint is what spends the hook budget. The duplication check is title-based: two pages on one
topic under unrelated titles need `reflect` to find.

## Hook budgets across harnesses (checked 2026-12-04; sources in the review transcript)

| Harness | Start / turn end | Session end | Units | Concurrency |
|---|---|---|---|---|
| Claude Code | 600 s default | 1.5 s budget, raised by a hook's timeout up to 60 s | s | parallel |
| Codex | 600 s default | 1 s default, 3 s max | s | parallel |
| Gemini CLI | 60 s default | not awaited | **ms** | parallel unless `sequential` |
| Copilot CLI | 30 s | 30 s | s (`timeoutSec`) | in order |
| Cursor / Cline SDK | ~5 s (terminal) / 3 s | fire-and-forget / ~3 s | s | - |
| git pre-commit | no limit | - | - | - |

Every harness fails open on a timeout: the hook is killed, its output dropped, the session goes on.
So a timeout never blocks; a Stop hook killed mid-run silently loses the gate's block message.
Budget rule for core: session end < 1 s (detach the work); start and turn end well under the 30 s
floor of the supported harnesses; set every timeout explicitly per manifest (Gemini in ms).

## Items

### Session-end capture

1. **done** Contract (`templates/tree/AGENTS.md`): file durable findings as you go; `wrap` files the
   rest; offer it once when the user signals they are finishing. Test: section 31.
2. **done** `wrap` skill description: offer it when the user signals the session is ending. Test:
   section 31.
3. **done** (664d3ff, revised after review) `wrap` step, type-aware, wrap only (the contract already says
   "consult first" and "link instead of duplicating"; wrap is the one filing path with no lookup).
   As first worded ("if a page covers it, update that page") it would fold a new dated review into
   an old analysis and lose the snapshot. Replace `skills/wrap/SKILL.md` "link, don't duplicate" with:
   "**Look before you file.** Run `wiki-query <subject>` for each item. A concept or entity that
   already has a page: update that page (one home per fact). An analysis, decision or note is a
   dated record: write a new page and link the earlier one; if it replaces the earlier conclusion,
   set `superseded_by:` on the earlier page. Never overwrite a dated record." Test: two string
   asserts in section 31. A lint advisory for title-overlap duplicates: skip (on the home wiki every
   hit would be a legitimate supersede pair).
4. **done** (8e49cc9, section 45) Positive test for the post-compaction capture pointer (`session-status.py`, source
   `compact` and `clear`). Until it exists, do not claim it in the talk.
5. **done** (8e49cc9: session start `contract:` and `VENDOR-CONTRACT` report; wiki-setup re-run adds) Contract changes do not reach existing wikis: the home wiki has no `AGENTS.md`
   (older engine). Decide: `wiki-vendor --install` reports a stale or missing contract, or the
   owner adds it by hand via `wiki-setup` (re-run fills gaps).
5a. **done** (a564fb4) Make STALE type-aware. It is a pure calendar check today (older than
   `stale_days`, `hooks/lint-core.py:250-256`; only `stale_exempt_dirs` skip it, home wiki: `journal/`
   only), which contradicts the template's own "Staleness (no calendar sweeps)" (`KNOWLEDGE.md`).
   Home wiki's 118 stale: concepts 56, decisions 25, analyses 13, notes 8, reference 6, entities 6,
   other 4. Decisions, analyses and notes age by design: about 47 of the 118 are noise, and the only
   way to clear one is `verified=now`, which invites rubber-stamping. Fix: by default exempt
   dated-record types (`decision`, `analysis`, `note`/`source-summary`) and pages carrying
   `superseded_by`; configurable. Deterministic, fixture-testable; home wiki drops to about 71.
5b. **approved** (via reflect R1-R5 and dogfood passes) The real backlog is about 56 concepts: `reflect` takes 15 pages a run and wrap
   re-checks only pages whose source changed this session, so nothing works through them. Decide a
   path (several reflect passes before the talk, or a wrap step "re-check up to N oldest stale pages
   you touched the subject of").
5c. **done, all of R1-R5** (8d8dff5, section 45; dogfood pass pending on the home wiki). **Reflect: never run on the home wiki** (0 reflection logs, 0 reflect commits in 458; ~43
   wraps). Why: nothing prompts it (`reflect_nudge_days` default 0); it cannot lower the stale count
   (Phase B stamps `verified` only on pages it edited, so "checked, still holds" is never recorded);
   its "oldest" slot sorts by `generated`, not last check (`reflect-scope.py:64`), so the same pages
   return every run; free-text sources show up as ORPHANED paths and never clear; two invocations
   plus a log edit is heavy. Today's scope (14 pages) is half analyses and notes. Proposed, ranked:
   - R1 record "checked, still holds": Phase A lists no-change pages with one evidence quote each;
     one batch checkbox sets `verified=now`. Skill text. Test: fixture pass drops STALE by the scope.
   - R2 fix scope: sort by last check (`checked_on`), draw from type-aware STALE (5a), `--type` and
     `--cap`, stop reading free-text sources as paths. ~30 lines + fixture; two runs give disjoint sets.
   - R3 inline mode: <= 5 proposals shown in chat, confirmed, applied in one commit; the log stays for
     larger passes and real contradictions. Wrap gets a mini re-check of up to 3 stale pages on the
     session's subject (extends wrap step 3).
   - R4 Codex fallback for the subagent step: review inline, one page at a time, cap 6. Verify on the
     work machine.
   - R5 event-based nudge (pages changed since the last reflection), not a clock; default on.
   Against the sources: matches Karpathy's lint checks (contradictions, superseded claims, missing
   pages, cross-refs, data gaps) and adds a human gate and contradiction classes; diverges on
   whole-wiki cadence (scoped) and staleness (OKF has no calendar rule: only `stale_after` and
   recorded `verified` events); lacks Karpathy's "suggest next questions and sources".
   Dogfood: home, one as-is pass now for a baseline (minutes, proposals, accept rate), then R1+R2+5a
   and two concept passes; target stale 118 -> ~72 -> <= 45, >= 50% accepted, <= 10 min per pass.
   Work: `reflect_nudge_days: 14`, reflect after each ingest, one Codex pass.
6. **later** A "nothing filed this session" nudge, only if dogfooding shows misses. If built: at
   session start (once, previous transcript), never a per-turn transcript scan at Stop.

### OKF conformance (review 2026-12-04; spec v0.3)

Premise checked: "use every OKF field" is not the goal. OKF makes every family optional and says
of `stale_after` "Do not invent one" (§5.5). The objective gaps are fields we claim to honour but
handle wrongly. Verdicts: `stale_after` YES (per page, never invented); `status: deprecated` with
`superseded_by` YES; `human:` verification OPTIONAL (explicit flag only); `sources[].id`/`title`
OPTIONAL; `author`, `last_modified`, `usage_count`, `usage_window`, `log.md`, Attested Computation NO
(no tool would read them; git is the history).

O1. **done** (a564fb4) `checked_on` uses the later of `generated` and the current `verified` (today a page
    rewritten after an old verification reads STALE). Fixture test.
O2. **done** (a564fb4) Unparseable `stale_after` is never fresh (§5.5/§11.2 MUST NOT); lint reports it.
O3. **done** (a564fb4) `verified` keeps the newest event per actor (a process stamp no longer erases a
    `human:` one) and `wiki-fm` accepts OKF's block-list form. Needed by reflect R1.
O4. **done** (a564fb4) STALE precedence (with 5a): superseded/deprecated -> skip; `stale_after` present ->
    it alone decides; else the type-aware calendar rule (configurable exempt types). `verified=now`
    does not clear a passed `stale_after`. Fixtures per branch.
O5. **done** (b48f0f5, `PORT-INDEXFM`, `lint --fix`) Native tree conformance: subdirectory `index.md` files carry frontmatter, which §8
    reserves (home wiki: 10 RESERVED_FRONTMATTER errors under `wiki-okf validate`). `lint --fix`
    strips it plus an advisory; the scaffold stops writing it; test: a scaffolded wiki validates 0 errors.
O6. **done** (b48f0f5) Write `status: deprecated` with `superseded_by` (merge-split, lint --fix, wrap text).
O7. **done** (b48f0f5, section 40) Export keeps `sources` sub-keys (`id`, `title`, `author`); round-trip test.
O8. **done** (a564fb4) `wiki-fm set <page> verified=now --by human:<id>` (explicit; agents never use it).
O9. **optional** Footnote-to-`id` lint, after O7.
O10. **optional** `generated.at` date-only on 259 pages (§5 SHOULD date-time); export converts; a mass
    rewrite would churn every page for no reader.

### Extension seam and budgets

7. **done** (664d3ff) Per-step time limits in `hooks/ext.py`: `check` 10 s, fails closed (`EXT-TIMEOUT`);
   `pre-commit-generate` 10 s, skipped with a warning; `session-context` / `stop` 2 s, dropped with a
   warning. Measured steps take <= 0.3 s, so the limits leave 7-30x headroom. Contract line: slower
   work is started detached by the extension, which owns its own queuing. Test in section 32 with a
   sleeping fixture step.
8. **done** (664d3ff) Fix `auto-commit.py:18`: Claude Code's documented SessionEnd budget is raised by a
   hook's timeout (up to 60 s), so our `timeout: 30` gives 30 s. Detaching stays right (Codex: 3 s
   max; Gemini does not wait).
9. **done** (48f9acd: missed-links 3.3 s -> 0.23 s; full lint 4.6 -> 1.4 s on 272 pages; target: full lint under 2 s at 300 pages, Stop with an edit under 3 s) Core lint speed is the budget item (5.7-7.9 s on 259 pages). Stop with an edit runs
   it. Fine for Claude Code, Codex, Gemini, Copilot; a measured target for larger wikis is needed.

7a. **done** (664d3ff) An old extension payload + new core refuses every commit
   (measured: home wiki clone, `EXT-CRASH worktrack ... failing closed`; old payload prints
   `INIT-FAIL=0`). Fail-closed is right, but the message gives no way out. Add to EXT-CRASH /
   EXT-API / EXT-MISSING: "to turn it off, remove '<name>' from extensions in wiki.config.json".
   Test in section 32. Handoff warns the work machine (done in `compendium-worktrack/HANDOFF.md`).

### Codex and other harnesses

10. **done in README/INSTALL** (664d3ff); deck: see 12-15. README, INSTALL and the deck say "Codex has no session hooks".
    Fact (Codex docs + source, Dec 2026): Codex auto-discovers our `hooks/hooks.json` (same format,
    sets `CLAUDE_PLUGIN_ROOT` for compatibility) and runs it once the user trusts it in `/hooks`
    (again after every plugin update). Today `auto-commit.py` deliberately no-ops on Codex payloads
    (`0b0ea6c`). Reword: "In Codex the commit gate and skills work; session start runs; per-turn
    auto-commit is not on yet."
11. **owner, on the work machine** Make Codex first-class. Checklist from the Codex source:
    - Windows: Codex runs hooks in the session shell (PowerShell or cmd), never bash; add
      `commandWindows` entries that call Git Bash or the Python launcher explicitly.
    - Stop output: Codex's Stop schema has no `hookSpecificOutput` (additionalProperties false);
      emit `systemMessage`, or `decision:block` + `reason`; exit 2 + stderr works as in Claude.
    - SessionEnd: max 3 s, default 1 s, `reason` always `other`; payload has no `turn_id`/`model`,
      so our Codex detection misses it; detect by transcript path (`rollout-*.jsonl`).
    - Transcript is Codex rollout JSONL (not stable, may be null): page attribution
      (`session-touched.py`) and the compaction capture pointer need a Codex reader or a fallback
      (e.g. attribute by mtime since session start).
    - `source` can be `fork`; `CLAUDE_PLUGIN_OPTION_WIKI_ROOT` is never set (use `$WIKI_ROOT`).
    - Tests: payload fixtures for both shapes on all three events; a real run on the work machine.
    Closes "in Codex, /wrap is the only capture path". Gemini after (timeouts in ms).

### Dogfood (home wiki, 2026-12-04)
D1. **done** Engine refreshed (b2ffc2f); `lint --fix` stripped 10 subdirectory index frontmatters (d8b17839).
D2. **done, awaiting owner's ticks** Baseline reflect pass (b3fd9502, `analyses/reflection-2026-12-04.md`):
    ~4 min end to end, 13 proposals across 9 pages (2 broken sources, 3 contradictions, 5
    superseded, 2 data gaps, 1 crosslink), 7 holds with evidence. Accept rate measured on apply.
    Found: quoted proposals carry links relative to their target page; the gate refused the log.
    Skill now says to quote them in a code span.
D3. **next** Two `--type concept` passes after apply; target 71 -> 45 or fewer stale, >= 50% accepted.
    Pass 1 done 2026-12-04 (home log `reflection-2026-12-04-c`, first under V6b, Fable reviewer):
    15 concepts; 5 source-settled edits applied, 6 holds recorded, 2 questions (owner answered both in
    one prompt, called the plain what/when wording "fantastic"), 3 proposals left open (one waits on a
    test). Owner time: one prompt. Concepts due a re-check 40 -> 32. Pass 2 is next.
D4. **done** (home wiki 77f603a8, 2026-12-04: AGENTS.md from the template, create-only) The home wiki
    had no AGENTS.md; session start said so.
D5. **done** (home wiki b935d677: `status: stable` + a `**Decision status:**` body line, owner chose
    body over a new key; superseded pages `status: deprecated`) 8 decision pages used `status:` for
    free-text states (PORT-STATUS).

### Gemini, Antigravity and a harness adapter (research 2026-12-04)

Owner: first-class Gemini after the talk; research and tooling for all harnesses first.

G0. **owner's call** Target. Gemini CLI was replaced by **Antigravity CLI** on 2026-06-18 for
    unpaid and Google One users (geminicli.com/docs/hooks/reference). Antigravity's contract
    differs: camelCase payloads (`transcriptPath`, `hookEventName`), SessionStart `injectSteps`,
    Stop `decision:"continue"`, timeouts in seconds (default 30); `agy plugin import gemini|claude`
    converts plugins. Decide Gemini CLI, Antigravity, or both (the adapter below serves both).
G1. **proposed** `hooks/harness.py` (~80 LOC): `detect` (explicit `--harness`, else
    `GEMINI_SESSION_ID` -> gemini, `CODEX_THREAD_ID`/`turn_id` -> codex, else claude; note Gemini
    also sets `CLAUDE_PROJECT_DIR`), `normalize` (AfterAgent -> Stop), renderers for session-start
    and stop output (Codex/Gemini: `systemMessage`, never Stop `hookSpecificOutput`); blocking stays
    exit 2 + stderr everywhere. auto-commit.py and session-status.py route through it.
G2. **proposed** Gemini transcript parser in `session-touched.py` (`messages[].toolCalls[]`,
    `write_file`/`replace`, `args.file_path`; JSON or JSONL); unknown format -> "not attributed",
    the existing other-session path.
G3. **proposed** Gemini packaging: manifest must be at the install root and `hooks/hooks.json`
    there uses Gemini event names, so it is generated: `scripts/build-gemini-extension.py` copies
    the plugin, overlays `harness/gemini/{gemini-extension.json,hooks.json}`, rewrites
    `${CLAUDE_PLUGIN_ROOT}` -> `${extensionPath}`, ships a release asset (or a `gemini` branch,
    `--ref gemini`). `WIKI_ROOT` is an extension `settings` entry (hooks get a sanitized env).
    Windows runs hooks in PowerShell with no per-OS command: a small Node launcher
    (`run-hook.mjs`, Node is Gemini's runtime) finds Git Bash via `git --exec-path`. This is an
    exception to the no-.mjs rule; flag it when built.
G4. **proposed** Tests without harnesses: per-harness payload fixtures (session-start, stop,
    stop-active, session-end), output-shape asserts, exit-2 fix loop, manifest lint (Gemini event
    names, no `CLAUDE_PLUGIN_ROOT` in the bundle), and a shell emulation of Gemini's hookRunner.
Gemini budgets: ms, default 60000, parallel; SessionEnd not awaited (our detached worker fits);
SessionStart `hookSpecificOutput.additionalContext` already matches our output.
Later harnesses, cheap with G1 (one detector line, one renderer, one manifest, fixtures): Cursor,
Kiro, Antigravity; medium: Cline, OpenCode (JS plugin shim); Copilot CLI session-end only.

**Decided 2026-12-04 (G0): Antigravity CLI is the target** (the current Google harness engineers
use). Corrections to G1-G3 from its contract (Fable research; checked against Google's own OKF repo,
which ships `.antigravity-plugin/plugin.json`, skills only):
- Manifest `.antigravity-plugin/plugin.json` at the repo root; hooks in a root `hooks.json` as named
  groups (`{"compendium":{"SessionStart":[...],"Stop":[...]}}`). No build step, no Node launcher (G3
  withdrawn).
- Events: SessionStart, PreToolUse, PostToolUse, PreInvocation, PostInvocation, Stop. **No
  SessionEnd**: session-end capture does not run there; the per-turn Stop commit carries it.
- Payloads camelCase (`conversationId`, `transcriptPath`, `hookEventName`, `continuationActive`).
  SessionStart output `{"injectSteps":[{"systemMessage":{"systemMessage":"..."}}]}`; Stop blocks
  with `{"decision":"continue","reason":...}` and exit 0. **A non-zero exit fails open**, so G1's
  "exit 2 everywhere" is wrong for Antigravity: the renderer must emit the decision JSON.
- Windows runs hook commands under `cmd.exe`: a polyglot `scripts/run-hook.cmd` (tested under cmd
  and sh) finds Git Bash.
- `agy plugin import claude` gives a broken result (SessionEnd dropped, outputs off-contract, exit 2
  ignored, `.sh` under cmd): ship our own manifest.
- Tests: G4's fixtures with Antigravity payloads and output shapes; a live run waits for an install
  (`irm https://antigravity.google/cli/install.ps1 | iex`, Google login or `GEMINI_API_KEY`).

**Built 2026-12-04 (G1, G2, G4; G3 withdrawn).** Contract re-checked against Google's docs by a Fable
agent (home wiki `reference/antigravity-cli-hook-contract.md`): no plugin-root variable for hooks
(cwd is the plugin root), Stop handlers are a flat list, Stop output is only decision + reason,
the polyglot `.cmd` was dropped (the Windows shell is not documented). `hooks/harness.py` translates
in and out; the bodies are unchanged except one entry line each. A Fable review found 9 issues, all
fixed with tests: an agy env var could flip a Claude payload (shape now wins), a JSON-encoded
`Path` and a `~` transcript path each disabled the block, a cancelled turn was forced on, a
non-UTF-8 payload byte dropped Claude's session report, and the launcher's own early lines were
Claude-shaped. Section 52 (39 asserts). Open: the Windows `bash` (WSL's comes first on PATH unless
Git Bash's is), documented in INSTALL 3b; a live run is W6.

### OKF v0.3 announcement, section by section (checked 2026-12-04)

Source: the v0.3 blog post (18 Nov 2026) and `SPEC.md` at open-knowledge-format@527e81a.

| Section | Compendium |
|---|---|
| Interoperability: YAML 1.2, CommonMark+GFM, RFC 3339; files without `type` skipped | yes; non-page files (AGENTS.md, extension output) are excluded via `corpus_exclude` |
| Trust: only current verifications count; `team:` is machine-confirmed | yes (`wikilib.trust`, `_instant(at) >= generated.at`; only `human:` is human-reviewed) |
| Bundles describe themselves (root `index.md` keys) | export writes them from `okf` config |
| Lifecycle: `superseded_by`, leave a deprecated stub on a move | yes (merge-split supersedes, never deletes) |
| One rule for links and paths (relative to the file, `/` from root, scheme = URL) | yes in lint, wikilib and export; `[[wikilinks]]` are not OKF links (§6.1): lint counts them |
| Extensions: keep unknown keys; `x-<producer>-<name>` | yes (`wiki-fm` keeps keys; export prefixes `x-compendium-`) |
| Versioning; deferred items (typed edges, `refuted`) | nothing to do |
| Use cases (`usecases/`: boundary, how to link, agent behaviour, example) | the post's `usecases/` link is 404 at 527e81a; nothing published yet. Our nearest match is `external-pointer` (link to a team-owned doc, don't copy it) |
| Agent skills okf-generate / okf-consume | not adopted wholesale: no commit gate, no source-change staleness. They are **not** BigQuery-based (BigQuery appears once in each SKILL.md, as an example type; `validate.py` and `scan.py` are plain PyYAML over a directory). Only `reference_agent` is BigQuery-only, because Google's sample bundles document BigQuery datasets; there is no performance idea to adopt (`scan.py` is an `rglob`; our BM25 + catalog is faster). Worth adopting: okf-consume's conflict order (V2) |
| Visualizer (reference_agent `visualize`, not in the post) | runs on the export unchanged (256 nodes, 944 edges) and on the working tree (263 / 1031). It draws edges from body links only, not from path fields. The owner presents Obsidian's graph instead |

Measured with Google's tools at 527e81a (Fable, 2026-12-04, on a clone of the home wiki at 493ab7e):

| | Working tree | Export |
|---|---|---|
| `validate.py` | 0 errors, 277 warnings (261 date-only `at`, 9 non-OKF `status`, 3 source descriptors, 2 frontmatter-less sources, 1 `superseded_by` without deprecated, 1 no root index), 19 info (unprefixed keys) | 0 errors, 5 warnings (links to unexported KNOWLEDGE/STATE/MANIFEST), 8 info (`aliases`) |
| `scan.py` trust (human / machine / unverified) | 0 / 2 / 259, same as `wiki-query --trust` | 0 / 2 / 254 |
| Not current | 9 (the non-OKF `status` pages) | 2 (the superseded pages) |

Interop, as the talk can say it: "Google's own OKF validator and reader run on the working wiki with
zero errors and no compendium tools, and compute the same trust tiers; what they cannot see is our
staleness clock and the gate. `wiki-okf export` produces the clean bundle for sharing." Caveats:
a non-OKF `status` reads as "not current" (8 PORT-STATUS pages here); housekeeping files read as
concepts; okf-consume's `scan.py` crashes in text mode on Windows on a non-cp1252 title (Google's
bug; `--json` or `python -X utf8` works); the export drops most `sources` (free-text descriptors and
paths into the unexported `sources/`).

V1. **done** `external-pointer` pages keep their target in OKF's `resource` (SPEC 4.1: the URI of the
    asset a concept describes; 8 entity pages already use it), not `remote_url`. `remote_url` joins
    `LEGACY_KEYS` (old pages still pass), `lint --fix` renames it, the export writes `resource`.
    `remote_path` (the path in the team's repo; not derivable from a URL in general) and `audience`
    stay ours. Correction: a URL in `resource` is **not** a graph edge (SPEC 6.4 needs a concept in
    the bundle); OKF tools report it as the concept's binding (the viewer's Resource link, `scan.py
    --json`). Test: section 47.
V2. **done** (`--trust` order + lapsed check, query skill, section 39; `sources[].last_modified`
    not built: no page records when a URL source last changed, so there is nothing to export)
    query skill adopts okf-consume's conflict order (current status, trust tier, not
    stale, later `generated.at`) and its "verified before the last change" report; export writes
    `sources[].last_modified` for URL sources when known; `sources[].id` + `[^id]` stay optional.
V3. **done** (NAV-ONLY; section 48) Orphans. Karpathy's gist lists "orphan pages with no inbound links" as a periodic,
    on-demand lint finding and something to see in Obsidian's graph; it never asks for zero or for
    blocking. Our zero-orphan gate is met by one index line, so it guarantees findability, not
    integration: 16 home-wiki pages are linked only from an index or STATE, and 3 small clusters
    hang on an index alone. Keep the gate (describe it as "every page is reachable"); add a
    report-only count of pages with no inbound link from a content page, fed to reflect as cross-link
    candidates; do not gate it (forced links are worse than none).
    **Draft design (2026-12-04, for review):**
    - *Definition.* `INDEX-ONLY <page>`: a page the orphan check covers (not `orphan_exempt`) that
      is linked, but every page linking to it is navigation: an `index.md` or a landmark file
      (`landmark_files`: KNOWLEDGE, STATE, ROADMAP...). Body links only, as for ORPHAN.
    - *Where.* lint-core, next to ORPHAN, from the inbound sets it already builds (`page_targets`);
      a summary counter `index-only:N`; budgetable like any advisory (`advisory_budgets.index_only`),
      no budget by default, so it never refuses a commit.
    - *Reflect.* reflect-scope adds INDEX-ONLY pages after missed links. The skill's instruction:
      the page usually already links out to its parent; propose the answering link from that parent
      (or another real neighbour) with the sentence that says why; if none is real, report the page
      as standalone (a hold), never invent a link.
    - *Expected on the home wiki:* 14 (8 concepts, 3 decisions, 1 initiative, 1 reference, the
      reflection log); archive/ and journal/ are already orphan-exempt.
    - *Open:* (1) a page reflect judged standalone stays reported by lint forever: accept, exempt by
      type or path, or drop it from reflect's scope once verified since its last change; (2) whether
      dated records (reflection logs) belong in it; (3) the name.
    **Fable review (2026-12-04): build with changes.** Measured on a clone (e13f99e): the draft finds
    14 (not 16); 6 have an anchoring sentence in a parent that tells the same story without a link,
    2 moderate, 3 borderline, 3 standalone (precision 43-79%). All 13 non-log pages came from
    wrap/session filing; wrap says "cross-link" (outbound only) and "an orphan gets an index line",
    which makes exactly these. Reciprocity (40.5%, 547 unanswered edges) is not a target: OKF links
    are directed, Karpathy never asks for backlinks, `wiki-query --backlinks` and Obsidian cover
    navigation. The value is content integration. Revised design:
    - `NAV-ONLY <page>`: a content page (`content_page()`), linked, not superseded, not
      `analyses/reflection-*`, with no inbound link from another content page; self-links never
      count (also fixes a hole: a page linking only to itself passes ORPHAN today). Counter
      `nav-only:N`; budget key `nav_only`, none by default. Per-page lines only for pages in the
      current change (like `missed-links-added`); the full list in `hooks/orphans.py`.
    - Wrap step 2 and ingest step 5 (the cause): when filing a page, link it from the existing page
      whose text covers the same subject, at that sentence; if none, leave it.
    - reflect-scope: up to 3 per pass, after source re-checks and missed links, skipping pages
      verified since their last change (a standalone hold leaves scope). Skill rule: propose the
      link at a sentence that already discusses the subject, quoting it; else "standalone" as a
      hold; never a bare "Related:" line.
    - Cost: no measurable lint time; ~45 lines of code, ~6-8 of skill text, 12 tests (incl. a
      negative control and the self-link ORPHAN case).
    - Side finding: `analyses/xstation-disc-queue-auto-advance.md:13` links STATE where
      `initiatives/game-curator.md` is meant.
    - **Fable diff review (2026-12-04), fixed before commit:**
      - Per-page note never fired for new pages: lint lists `git ls-files`, so a page is invisible
        until `wiki-commit` stages it, and gate mode hid advisories. Now the gate passes
        `NAV-ONLY` through as a note and `wiki-commit` prints it on success (tested end to end
        with the installed hook).
      - Reflect could not tell which scoped pages were nav-only (one entered as a due page and
        could have been held without the link question). The scope list now marks `(nav-only)`.
      - Nav quota was not scaled to `--cap` (cap 3 gave all slots to nav pages): now at most
        cap/5.
      - A `nav_only` budget blocked a commit without naming a page: lint-core now lists every
        nav-only page when the budget is set. Docs call the budget a ceiling.
      - Lint text made conditional ("if a page's text already covers its subject, link it at that
        sentence; otherwise leave it"); hint lists `.md` pages only; exempt dirs inside
        `content_dirs` no longer cite; separate `WIKI_LINT_LIST_NAV`; no end-of-line anchor.
      - Self-link change moved to CHANGELOG "Changed" with its remedy (another wiki with an
        `orphan` budget could fail its next commit).
      - Measured on a clone of the home wiki: orphans 0 before and after; 15 nav-only (the 15th
        is `initiatives/game-curator.md`); reflect-scope +1.1 s.
    - **Decided: no standalone marker** (Fable's recommendation). "Standalone" is a claim about the
      rest of the wiki, which changes without this page, so a per-page marker cleared on the page's
      own change has the wrong trigger. The skip now expires: a nav-only page leaves reflect's
      queue only while its verification is younger than `stale_days`. No new frontmatter.
V4. **done** (TYPE-DRIFT in vocab-check, section 50; advisory, budget `type_drift`; the home
    wiki's 12 pages retyped by hand, not by a --fix) Type drift advisory: `note` on 10 pages vs `notes` on 1, `decision` 2 vs
    `decision-log` 46; `type_requirements` is keyed on `notes`, so the 10 `note` pages skip the sources
    check. Either an advisory for near-duplicate types or a `lint --fix` merge on the owner's say-so.
V5. **done** (OVERSIZE in lint-core, `page_max_words` 8000, tables and code excluded, mostly-table
    pages are data; section 51; home wiki: 1 page) Size outlier advisory: `initiatives/mcp-midi-control.md` (17k words, 107 outbound
    links) and `reference/movie-collection.md` (21k words) are god-pages the graph shows and lint
    does not; merge-split exists for this.
V6. **done** (section 49, `evals/reflect-lanes.example.md`; Fable's revised rule; no
    `reflect_auto_apply` key yet: add it once a few passes show no reverts) Reflect asks the owner the wrong questions (first apply, home wiki 723eb3c,
    2026-12-04). The owner approved all 13 proposals but was unsure of most: "These notes are mostly
    managed by the agent so fixing them that way is difficult." What only the owner knew was absent
    from the log: the clock master had moved on again (MPC One G2 under test), so two "confirmed"
    edits were already stale and were rewritten at apply time. Proposal: split findings by who can
    settle them. (a) Settled by a quoted file or source (broken source path, renamed file, shipped
    package, README table): the agent applies them in their own revertable commit and lists them.
    (b) About the owner's current state or intent (rig topology, what is in use, plans): a few
    plain-language questions, asked before the edit is written. Keep `genuine-contradiction` and
    anything below `confirmed` in (b). Measure on the next pass: questions asked, edits reverted.
    **Fable review (2026-12-04): build, revised.** As written, the two tests disagree on exactly the
    two stale edits (both `confirmed` with quoted lines from `rig-current.md`, so "settled by a file"
    puts them in (a)), and nothing says which wins. Revised rule, first match wins:
    1. (b) ask: present-tense state outside any file ("could this be false tomorrow with no file
       changing?": cabling, what is in use or installed, plans, preferences), or evidence that is only
       a wiki page or a local-machine observation. A wiki page is never the evidence for a fact edit.
    2. (a) apply: a primary artifact read this pass (repo file at HEAD, commit, staged source, fetched
       URL), quoted; a kind on an allowlist (broken-source, stale-superseded, version-difference,
       weak-crosslink with a quoted sentence, holds with positive evidence); a bounded replacement (no
       retitle, no dropped section, no new page).
    3. (c) everything else stays today's checkbox proposal (genuine-contradiction, reported, rewrites).
    On the first pass: 6 edits + holds in (a), 2 questions (the clock, one fact), 4 proposals.
    - Show the (a) diffs and take one "go" before writing (the Stop hook commits and pushes at turn
      end, so there is no "after commit, before push" window); a `reflect_auto_apply` key (default
      false) once a few passes pass with no reverts. The skill commits (a) itself in one commit
      ("Reflect YYYY-MM-DD: N source-settled edits") and reports the revert command.
    - Questions: at most 3 per pass, one per fact, about the world with the wiki's claim and its date;
      accept "in flux" / "not sure". The answer lands on the fact's home page only (others point to
      it), attributed inline; no `verified --by human:` (one fact, not a page review). In plain chat
      the questions end the turn and nothing is written for them; non-interactive runs write them to
      the log under "Questions for the owner".
    - Holds need positive evidence ("nothing contradicts it" is not evidence); never auto-verify a
      page whose central claim is owner state.
    - Tests: lint fails a log item under "Applied from sources" whose evidence resolves only to a wiki
      page; revert restores the tree byte for byte; an eval with a negative control (an entity's
      clock claim vs an unverified 60-day-old hub page: no edit, exactly one question).
    - Seen in 723eb3c: the MPC answer went into three pages (am4, rc-505mk2, rig-current); it belongs
      on rig-current only, with pointers.
    - **First pass with lanes (home wiki, reflection-2026-12-04-b):** the "go" and the one
      owner-intent question (fractal-midi repo visibility) worked. Three misses, fixed as V6b (**done**, section 49 pins):
      (1) the owner asked of the proposals "are these old todo items?": two were the page
      contradicting its own primary source (a wrong count, a wrong milestone claim), labelled
      `genuine-contradiction`, so they fell to proposals. A page vs its own cited or found source,
      with the source quoted, is a correction, not a judgment: route it to apply. Keep
      genuine-contradiction for two wiki pages disagreeing. (2) Do not ask the owner to tick holds;
      the agent records them (evidence is checked by the script). (3) A question about something the
      agent did on the owner's behalf (public launch posts) must say what it is and when, or the
      owner cannot recognise it.

### The thesis, checked (Fable, 2026-12-04)

"Nobody else maintains a wiki over time" is **false as stated**: Karpathy's gist itself says the wiki
"stays maintained because the cost of maintenance is near zero", and several tools do some of it:

| Tool | Has | Lacks |
|---|---|---|
| kfchou/wiki-skills | pre-commit hook, two deterministic gates that block (contradiction flags, frontmatter, broken links, slug collisions) | orphans, source-change or calendar staleness, supersede |
| LucasAlvarezS/soou | stale when sources changed (content hash); supersede, never delete; health check | blocking gate |
| david-engelmann/perishables | source drift by SHA-256; `stale_after` audit; CI exit code | link/orphan lint, reflect |
| okf-memory/okf-agent-memory | quality-score gate for CI/pre-commit; 0 broken links / 0 orphans; drift on code refs | shipped hook; drift on cited sources |
| langchain-ai/openwiki | per-claim evidence; scheduled CI opens a docs PR | commit gate |

Each capability exists somewhere; none found combines a blocking commit gate with
source-changed-since-verified staleness (and none uses git history rather than content hashes for
it). Talk wording: "Plenty of tools build or lint an LLM wiki; we found none that combines a commit
gate that refuses broken pages with flags on pages whose sources changed since they were last
verified." Say "that we found", never "nobody". Owner prefers a positive headline (2026-12-04):
"Compendium maintains your wiki: it keeps it correct as it grows. Every commit is checked and a broken
page is refused; every page whose sources changed is flagged for a re-check." The comparison line is
the answer if asked "doesn't X do that?". README updated to match.

### The presentation deck is temporary (owner, 2026-12-04)

`docs/presentation/compendium-workflows.html` (Workflows and Frontmatter tabs) exists for the
2026-12-07 talk, not as lasting documentation. After the talk, absorb what earns a place into the
proper docs (README, INSTALL, `plugins/compendium/docs/frontmatter-fields.md`, the skills), then
retire the page; test section 46 pins the Frontmatter tab to the code and moves with it. Until then,
keep it accurate but do not grow it. Not yet in it: Antigravity support, reflect V6b, the wrap fixes.

### Wrap, dogfooded skeptically (home wiki, 2026-12-04)

The owner asked whether a real wrap was useful. It filed facts but missed what mattered: unreleased
work stranded on a local branch was filed as new, though `decisions/release-cut-must-be-always-possible`
records the same failure (a recurrence the owner had noticed: "again"); STATE's focus block kept
done "owner next" lines; the session was wrapped from a compaction summary; facts went to agent
memory as copies; adding `sources:` made two pages due at once; the mini re-check was skipped
silently. All six are now steps in `skills/wrap/SKILL.md` (section 53). Open: a session-start nudge
for local-only work in repos the wiki tracks (the safeguard the recurrence shows is missing).

### Work-machine test plan (owner, 2026-12-05)

W1. Codex: `/hooks` shows and trusts compendium's hooks; one turn edits a page -> committed; a broken
    link -> refused and fixed; `commandWindows` path works from PowerShell.
W2. **done** (work machine, 2026-12-05) Live end-to-end: `bash tests/live/claude-e2e.sh` (needs `claude` logged in).
    14/14 pass. First run found: bare `python` was a version-manager shim with no version (script
    now prefers python3); the session loaded the tester's own MCP servers and settings, 567K
    tokens and $1.57 per run, now isolated ($0.009); `tests/fixtures/ext-demo` was gitignored,
    so section 32 failed on every fresh clone (rebuilt from the tests, df8f444).
W3. Migrate the work wiki on a branch (`/migrate`), read the verify report, merge.
    **Run 2026-12-05 (engine already current; 944 pages):** check found 1 `timestamp` and 6
    `synthesized_from` pages plus 5 pages a YAML parser rejects (agent-memory files with an
    unquoted `: ` in `description`, fixed by quoting). Four defects, three fixed: apply skipped a
    folded comma list of sources without a word, so verify passed with 6 legacy pages left
    (58c1c8c: converted, and any page still on an old key is named `LEFT`); verify then read the
    folded block's indicator and trailing commas as lost values (3c47dca); a link to a gitignored
    file (present in the checkout, absent in the worktree) failed the gate only in the worktree
    (fixed in the wiki; open: should the gate refuse a new link to an ignored file, since every
    clone breaks on it?). Open: `merge --ff-only` on a wiki whose sessions commit every turn
    refuses as soon as any session commits; a rerun is minutes, but the handover should say so.
    Final: 8/8 PASS, 7 pages converted. Merge is the owner's.
W4. **Dogfood reflect on the work wiki (owner's ask, 2026-12-04).** The home log is done (two
    passes, 2026-12-04). The work wiki has many more analyses, so it is the better test of the three
    lanes (V6, V6b): run `/reflect` there more than once, e.g. a default pass, then `--type analysis`.
    Per pass record in this plan: scope size and time; applied / questions / proposals / holds counts;
    edits reverted afterwards; any question or proposal the owner could not answer or did not
    understand (the home passes found three such misses, V6b). Expect analyses to contradict each
    other more often than home concepts did: that is the real `genuine-contradiction` case, so check
    it routes to proposals in plain words. Fix the skill where it misroutes; add the case to section 49
    or `evals/reflect-lanes.example.md`.
    **Pass 1, 2026-12-05 (default scope, current skill from the repo):** 15 pages scoped of 225
    candidates (23 due); subagent about 25 min, the owner's part one question round. Applied 6,
    questions 0, proposals 4 (all ticked), holds 6 recorded (1 more unchecked: network flaky), 0
    reverted. Aim review: 12 still true, 2 carrier-missing that the owner retired, a verdict the
    rules lacked (the work-tracking extension now has it). Findings: the session had loaded an older cached
    skill with no lanes (a plugin update needs a new session; ran the repo copy); the nav-only
    check accepted an archive page as content though lint counts archive as navigation (skill
    wording fixed); the small-pass rule held (4 proposals, no genuine contradiction, inline). No
    analysis-vs-analysis contradiction surfaced, so the genuine-contradiction routing is still
    untested: pass 2 with `--type analysis` on pages that share a subject.
    **Pass 2, 2026-12-08 (`--type analysis`):** 15 pages scoped of 103 candidates, in three
    same-subject clusters; subagent about 6 min. Applied 8, questions 2, proposals 2, holds 6,
    unchecked 1; small pass, so inline (owner's go and answers pending; reverted count recorded
    when applied). The first analysis-vs-analysis disagreement surfaced: an older plan says a
    mapping step was ruled out, a later spec plans it. No file settles it and it is a plan, so lane
    rule 1 made it a question naming both pages: the right call, but the skill only listed
    contradictions under Proposals. No `genuine-contradiction` in the strict sense (same fact, same
    time) has surfaced in either pass. Skill fixed (section 49 pins each): a contradiction about a
    plan or the owner's state is one question quoting both pages, with its classification, not
    also a proposal; a link backed only by its sentence is a proposal (the evidence check refuses a
    wiki page, so rule 2 could never apply it); a dated record keeps a superseded claim and gets a
    dated note, in A2 and Phase B (both for edits and for answers); a nav-only link may land on a
    page outside the scope, routed like any link, and the nav-only page holds only once it is
    applied. Eval case 2 added to `evals/reflect-lanes.example.md`. Codex reviewed (three rounds,
    8 findings, all fixed). Minor, not fixed: `reflect-scope.py --help` is read as the wiki root.
    **Pass 2 applied, same day:** the owner said go, answered both questions and ticked both
    proposals; 0 reverted. Two misses. (a) One question asked whether a folder on this machine
    still existed: the owner asked why he was asked when the agent could check. A fact about files
    or settings outside the wiki that a read can settle is now checked, not asked (cited by
    absolute path: the evidence check reads `../x` as a wiki path). (b) Another session's Stop hook
    auto-saved the tree mid-apply, so the applied lane and the answers landed mixed in three
    commits and are not separately revertable. The skill now commits each lane before writing the
    next, and stops and names the commits when a hook took any of them. A shared lock between
    `wiki-commit` and the auto-save hook would guarantee the split; not built (design change).
W5. **done** (2026-12-05; c0b1a2a) A pointer page failed a wiki that declares `types` and budgets dead ends
    at 0; engine-written types are now always known and a pointer is never a dead end. A vault
    note cannot be a pointer (`--url` is http(s) only); the vault was not written. Was: Guidebook and Obsidian vault: `wiki pointer` one guidebook page and one vault note; confirm the
    pointer page passes lint and the vault's own frontmatter is untouched (we never write there).
W6. Antigravity (if allowed at work): install, `agy plugin validate` on the repo once G1 lands.

### Presentation (owner's deck)

12. **done** (266a71f) Heading "Nothing is lost when a session ends" -> "Nothing written is lost when a
    session ends" (the tests show the narrower claim).
13. **done** (266a71f) Wrap line: "Commits are automatic: every turn, whatever the agent wrote is checked
    and committed. At the end of a session I run /wrap, and the agent decides what from the session
    is worth keeping and files it. I pick the moment; it does the judgment."
14. **done** (266a71f) Remove the add-on from the deck (6 spots: the worktrack-setup step, "pull, health,
    board", "Brief (add-on)", "two plugins", the "Brief + board" card, "Show the work board").
15. **done** (266a71f; refreshed: 272 pages, 71 due, lint 1.4 s) Optional honest number: on a 259-page wiki, 0 orphans, 0 collisions, 0 missed links;
    46% of pages are due a re-check (what `reflect` and `stale-source` are for).

### Home wiki and the add-on

16. **done** (home wiki: f196a55 unlist + board pointer; 3244448 engine via `wiki-migrate`, verify 8/8 PASS on a clone and for real; add-on uninstalled) Turn work tracking off on the home wiki (clone first), uninstall the
    add-on on this laptop.
17. **done** Add-on handoff: `compendium-worktrack/HANDOFF.md`, CHANGELOG "Core stands alone".
