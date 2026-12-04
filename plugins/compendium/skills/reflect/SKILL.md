---
name: reflect
description: >-
  Run a SCOPED, REVERSIBLE semantic-staleness reflection pass over the wiki: surface
  contradictions, stale/superseded claims, missing concept/entity pages, and weak cross-links,
  written as a PROPOSAL to a dated reflection-log note (no page edits) for the user to confirm
  before anything lands. Use after ingesting a source, at a cooldown, or when stale-source.py /
  missed-links flag a cluster. Two phases: propose, then (after confirmation) apply.
---

# Reflect: scoped, reversible semantic-staleness pass

The judgment half of Lint (contradictions, supersession, missing pages, weak cross-refs) that the
deterministic `lint.sh` cannot do. It is **scoped** (never the whole wiki) and **reversible**: it proposes
edits to a dated reflection-log note and changes **nothing** until the user confirms. No model writes to the
wiki on a hook; git is the audit trail. See the Staleness policy in the wiki's `KNOWLEDGE.md`.

**Wiki root.** The configured root is `${user_config.WIKI_ROOT}`. If that is empty or still reads as a placeholder (no root configured, or a harness that does not fill it in), use `$WIKI_ROOT`, else `~/wiki`. The shell does not carry the configured value, so in the commands below `$WIKI_ROOT` stands for this path: write the path itself into each command. Run Python scripts through `hooks/wiki-python.sh` exactly as written below, never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows (where `python3` may be the Microsoft Store stub). Run the scripts from `$WIKI_ROOT/hooks/`.

## Phase A — PROPOSE (no page edits)

### A1. Compute the bounded scope
```bash
bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/reflect-scope.py"                  # source re-checks + missed links + up to 3 nav-only + longest-unchecked due pages
bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/reflect-scope.py" --range <A>..<B> # after a specific ingest/commit range
bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/reflect-scope.py" --type concept   # one type at a time (--cap N to size the pass)
```
Use the printed list (capped at 15). Do not expand beyond it mid-run. Due pages come longest-unchecked
first, so recording "still holds" (below) moves the next pass on to new pages.

### A2. Reflect in a SUBAGENT (context isolation)
Spawn a subagent that READS the scoped pages **and their `sources:`** and returns findings
only (it must not edit any page). If the harness has no subagents, review inline instead: one
page at a time, scope capped at 6 (`--cap 6`), findings written to the log as you go. Per finding: **page** + **kind** (`contradiction` | `stale-superseded` |
`missing-page` | `weak-crosslink` | `data-gap`), the **current** claim (quoted) and the **proposed** change
(exact new text, or "create concepts/x.md"), a **rationale** (cite the source/contradicting page), and a
one-word **confidence**: confirmed / reported / inferred / unconfirmed. Every `contradiction` finding also
carries a **classification**, exactly one of: `genuine-contradiction` (the pages disagree about the same
fact at the same time) · `version-difference` (both were true, at different times; the world moved) ·
`scope-difference` (both true, over different populations/conditions) · `terminology-difference` (same
fact, different words) · `unresolved-uncertainty` (not enough evidence to call it either way) — plus a
one-line reason for the call.
A scoped page marked `(nav-only)` in the scope list (only indexes and landmarks link to it, whichever
rule brought it in) gets one extra question, asked before it can be recorded as holding:
which content page's text already discusses its subject? Look first at the pages it links to, then
`wiki-query` its title. If one does, the finding is a `weak-crosslink` on **that** page: quote the
sentence and propose the link there, in the sentence. If none does, the page holds as standalone
(say so in its quote line). Never propose a bare "Related:"/"See also" line: a forced link is worse than none.
For every scoped page with **no** finding, the subagent returns it as **holds**, with one short quote
of the page's central claim and what supports it now (a source line, another page, or the current
state it checked). No evidence, no "holds": a page it could not check is listed as `unchecked`.

### A2b. Extension review steps
An extension's section in the wiki's `AGENTS.md` (between its marker lines) may add a review step
here, with its own finding kind and how Phase B applies it. Run each such step with the same
subagent and put its findings in the same log.

### A3. Write the reflection log (the reversible artifact)
Write to `analyses/reflection-YYYY-MM-DD.md` (do NOT touch target pages). Frontmatter `type: analysis`,
`title`, `generated`, `sources:` = the scope list. Body: one **checkbox per proposed change**,
grouped by page, quoting current + proposed + why + confidence. Put quoted text that contains a markdown link in a code span: its links are relative to the target page, not to `analyses/`, and the gate would read them as broken. Group contradiction findings by
**classification**: `genuine-contradiction` and `version-difference` get a normal edit-proposal checkbox
each (these are the only two that produce edit proposals by default); `scope-difference`,
`terminology-difference`, and `unresolved-uncertainty` are listed under their own headings, unchecked and
with no proposed edit, for the user to judge. Under **Checked, still holds**, one checkbox per holds page
with its evidence quote, plus one batch checkbox ("record all of these as verified"). Add a line to
`analyses/index.md`, run the lint (green), and commit ("Propose reflection edits YYYY-MM-DD"). Nothing in
the wiki has changed yet.

### A4. Report
Give the user the path to the reflection log and a 2-line summary (N proposals across M pages, K still
hold). They check the boxes they approve (or edit/delete items).

**Small pass (inline):** when the pass has at most 5 proposals (the holds batch counts as one) and no
`genuine-contradiction`, skip the log: show the proposals and the holds list in chat and ask once. On
the user's yes, apply them as Phase B does, in one commit ("Reflect YYYY-MM-DD: N edits, K re-checked");
nothing is written without that yes. Larger passes and genuine contradictions keep the log.

## Phase B — APPLY (separate invocation, only confirmed items)
When the user says apply:
1. Read the reflection log; act ONLY on items checked `- [x]`.
2. For each: edit the target page. `stale-superseded` → follow the supersede convention (replace the claim;
   if the old version matters, move it to `archive/` with a status token + a relative-md pointer to the
   successor). `missing-page` → create it (OKF frontmatter + `sources:`) and link it. An edit is a
   meaningful change: move the page's `generated` with `wiki-fm stamp <page>`, and do not also record
   `verified` for it (OKF 5.2-5.3: a verification counts only for text that existed when it was made,
   and the run that wrote the text does not verify it).
3. For each checked **holds** item (or all of them, when the batch box is checked): record
   `wiki-fm set <page> verified=now`. The actor stays the process (`okf.actor`): ticking a box is
   not a person reviewing the page, so never `--by human:`. A page with a passed `stale_after:` is
   not cleared by this; propose a new date or its removal as an edit instead.
4. For an extension's finding kind, apply it as that extension's `AGENTS.md` section says.
5. Mark each applied item `- [x] APPLIED`.
6. Run the lint (green) + `stale-source.py` (touched pages should clear), then commit ("Apply confirmed
   reflection edits YYYY-MM-DD").

## Principles
Reversible (unconfirmed proposals never land; propose and apply are separate commits) · scoped (never a
whole-wiki sweep) · subagent isolation (only findings return) · human-in-the-loop (no unconfirmed writes) ·
one-word confidence, no decay math; supersede, never age-expiry.
