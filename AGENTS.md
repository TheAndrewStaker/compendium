# compendium — contributor guide (for AI agents and humans)

This is a generic, open-source-bound, dual-harness agent plugin: a compounding knowledge wiki based on
the Karpathy LLM-Wiki pattern and Google OKF. It ships as two plugins from one marketplace, `compendium`
(core) and `compendium-worktrack` (the work-tracking add-on). Docs name the repository
`TheAndrewStaker/compendium`; the owner renames it from `llm-wiki-plugin` at the 0.2 merge (GitHub
redirects the old URL).

## Project intent

**OKF defines the file. Compendium is what keeps the files true.** The format is deliberately
minimal; this project's value is enforcement of it: deterministic checks that run on every commit,
without anyone asking, and fail closed. Judge every change by whether it makes the wiki more
reliably true, not by how many fields or features it adds.

What that means in practice, and what to protect:

- **Every commit is checked**, not only when someone remembers to lint. Karpathy's lint runs when you
  ask; ours runs on every commit, lists the pages that link to the change with the reason each is
  listed, and records what the committer chose to leave.
- **Truth over time:** staleness triggered by source changes, catching a date bumped with no real
  change, supersede instead of delete, cited answers that show each page's trust level.
- **Follow the standard the way it asks.** Pages are OKF v0.3; our own keys are few, each read by a
  tool, none required, and leave as `x-compendium-*` on export. Google's reference validator is
  pinned in `tests/vendor/okf` as an oracle: an export must pass it with 0 errors. When OKF changes,
  update the pin and let the tests show the gap; do not fork the spec.
- **Upgrades prove themselves.** A wiki on any earlier engine upgrades on a branch and `wiki-migrate
  verify` checks nothing was lost (page text identical apart from line endings and repointed
  engine links; every frontmatter key and value kept; other files kept; no lint counter rises). A change that would make an existing wiki fail that is a breaking change.
- **No agent required in the loop.** Everything deterministic runs from a shell or CI.

**The work-tracking add-on applies the same idea to work: work state is data, checked like pages.**
Most agent work tracking lives in chat history and is lost when the session ends; here it lives in
the wiki and survives sessions, agents and machines.

- **An initiative is an outcome you own** whose end state spans sessions and carries state (a next
  step, a wait, a verification). Research is an `analysis` linked from it; a one-session fix is a
  journal line. Its state is frontmatter (`assignment_status`, `next`, `waiting_on`, `priority`),
  validated at commit like any other gate, and changed with `wiki-fm`, which refuses what the gate
  would reject.
- **Derived views are generated, never hand-edited:** the `STATE.md` board ranks initiatives from
  their frontmatter, so it cannot disagree with them.
- **The owner decides; agents record.** Priority changes only on the owner's explicit statement,
  dated; the owner queue holds what needs the owner and expires what no longer does, visibly and
  reversibly.
- **Work must leave a trace.** The log guard notices a session that committed elsewhere without
  writing anything to the wiki; `brief` starts a session from recorded facts plus a read-only check
  of what changed on its own.
- **Optional and hookless.** Core runs it as an extension; a wiki without it runs none of its code.
  Core names it only in transition data (`hooks/ext.py` LEGACY, `bin/wiki-fm` MOVED), removed one
  release after 0.2; until then that check reads `initiatives/`, `journal/` and `open-asks/` at
  each Stop in a wiki that has not declined it.

Claims in docs and talks must be ones the tests show. Use "checked by OKF's own validator: 0 errors",
not "superset of OKF at the MUST level" (any Markdown file with `type:` qualifies) or "we only add
aliases" (wrong, and counting fields is the wrong measure). State scale honestly: what has been
measured, and what is next.

## The overriding rule: no organization-specific content

This repository must work for any user on any machine. Never add employer-specific information: no
organization names, people, products, internal URLs, private terminology, confidential data, or
machine-specific paths. This applies to code, comments, examples, fixtures, documentation, and commits.

- Host-specific settings belong in that wiki's `wiki.config.json` or `status.d/` extensions.
- Re-author dogfooded improvements generically before they land here.
- If content might be too specific, use a neutral placeholder.

## Development loop

The maintainer dogfoods this repository through live skill links. Improvements found in daily use should
be made here, kept generic, and verified before commit.

1. Read the relevant skill and deterministic scripts before changing behavior.
2. Run `bash tests/run.sh` (all sections in parallel; `bash tests/run.sh <substr>` runs only
   matching sections, `--list` lists them). Add assertions for new behavior to the matching
   `tests/sections/NN-<subject>.sh`; a new section sources `tests/lib.sh` and ends with `finish`.
   Each section builds every fixture it uses, so sections never depend on each other.
3. Run both plugin validators when available:
   - `claude plugin validate .`
   - `python3 ~/.codex/skills/.system/plugin-creator/scripts/validate_plugin.py .`
4. Keep each behavioral phase in a focused commit.
5. Close the loop in the same session. A dogfooding wiki carries a vendored copy of the engine
   (`hooks/`, `bin/`, listed in its `hooks/VENDOR.manifest`), so a commit here does not reach it on its
   own. After a change to a vendored file, run `bin/wiki-vendor --manifest` here and commit, then
   `bin/wiki-vendor --install <wiki root>` and commit the wiki.
   The reverse holds too: never fix a vendored file inside a wiki; fix it here, then refresh.
   `vendor-check.py` names both gaps (`VENDOR-BEHIND`, `VENDOR-AHEAD`) in lint and at session start.

6. Maintainer gate for the no-org rule: `git config llmwiki.orgDenylist <private list>` and
   `git config core.hooksPath scripts/maintainer-hooks`. The hooks run `scripts/check-no-org.sh --strict`
   on the staged blobs, the commit message, and every commit about to be pushed; strict mode fails when
   the list is missing. The list never enters this repository.
7. Before pushing a change to install or hook wiring, run `bash tests/install-smoke.sh`.

## Core and extensions: the boundary rule

The core is the wiki: setup, adoption, frontmatter, the lint gate, links and dates. Work tracking
(initiatives, the board, queues, the journal, the log guard) and other optional layers are
**extensions**, run by `hooks/ext.py` through the phases of contract v1 (documented in that file;
the plan is `docs/plans/core-worktrack-split.md`).

- Core lifecycle scripts (`pre-commit`, `lint.sh`, `auto-commit.sh`, `session-status.sh`) never
  name an extension, its scripts, its config keys or its gate codes. They call `ext.py` at fixed
  points. A test enforces this.
- An extension reaches core only through the contract (phases, JSON channels, the runner's
  environment) and `wikilib.STABLE_API`. Adding a name there is cheap; changing one is breaking.
- No PostToolUse hooks: work that needs a session's history reads the transcript at Stop.
- Layout: `plugins/compendium/` is core (all hooks), `plugins/compendium-worktrack/` is the
  hookless work-tracking add-on. Its `ext/worktrack/` payload is vendored into a wiki's
  `.wiki/ext/worktrack/` by `bin/worktrack setup`; its `hooks/wiki-python.sh` is a byte copy of
  core's (a test checks). Signals ship as a built-in opt-in extension (`hooks/ext/signals/`).
- The only places core may name an add-on are transition data: `LEGACY` in `hooks/ext.py` and
  `MOVED` in `bin/wiki-fm`, both removed one release after the 0.2 cutover. A test scans the
  whole core tree (`tests/sections/34-split-boundary.sh`).

## Versioning

Until the first public release, `.claude-plugin/plugin.json` carries no `version`: Claude Code then
treats each commit as a version, so every push reaches installed users. The marketplace entry never
carries one. The release checklist sets it; after that, bump it with every shipped change.

## Conventions

- Commit identity: `Andrew Staker <stephenstaker@gmail.com>`. Do not add AI attribution trailers.
- Portability: bash plus stdlib-only Python on macOS and Linux; on Windows, Git for Windows (Git
  Bash) plus Python 3.8+. Call Python through `hooks/wiki-python.sh` in hooks and scripts, never a bare
  `python3`; agent-facing commands in skills and templates do the same, as
  `bash "<root>/hooks/wiki-python.sh" "<root>/bin/<tool>" ...`. The launcher picks a real interpreter
  (on Windows `python3` may be the Microsoft Store stub) and sets UTF-8 I/O and no `__pycache__/`.
  Python that prints must still not assume a UTF-8 console: `wikilib` pins UTF-8 on the standard
  streams for any script that imports it. Hook output must stay clean on `core.autocrlf` hosts, so
  shell hooks and `wikilib` silence git's CRLF notices (`core.safecrlf=false` via `GIT_CONFIG_COUNT`).
  `jq` is optional.
- Configuration: host-specific values load from `wiki.config.json`; root resolution is explicit argument,
  then harness-specific plugin option, then `$WIKI_ROOT`, then `~/wiki`.
- Canonical agent instructions live in `AGENTS.md`. `CLAUDE.md` imports this file for Claude compatibility.
- Shared workflows live once under `skills/`; harness manifests point at the same directory.
- Preserve user changes in dirty worktrees and avoid destructive git operations.

## Publish gate

- Ship the complete Apache-2.0 license and a NOTICE attributing the Karpathy LLM-Wiki gist and Google OKF.
- Treat the working wiki and its exported OKF bundle as separate trust/privacy boundaries; test both.
- Run a history-aware secret/PII scan and manually inspect every tracked file for private residue.
- Manifests, marketplace metadata, skill prefix and install docs are `compendium` (0.2). Renaming the
  GitHub repository is the owner's step at the merge (`docs/MIGRATING-0.2.md`).
- Document security boundaries, contribution rules, compatibility, and migrations.
