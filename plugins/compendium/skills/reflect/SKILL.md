---
name: reflect
description: >-
  Run a SCOPED, REVERSIBLE semantic-staleness reflection pass over the wiki: surface
  contradictions, stale/superseded claims, missing concept/entity pages, and weak cross-links,
  sorted by who can settle them: edits a primary source settles (shown, applied after one "go"),
  a few questions only the owner can answer (current state, plans), and proposals the owner ticks
  in a dated reflection-log note. Use after ingesting a source, at a cooldown, or when
  stale-source.py / missed-links flag a cluster. Two phases: propose, then apply.
---

# Reflect: scoped, reversible semantic-staleness pass

The judgment half of Lint (contradictions, supersession, missing pages, weak cross-refs) that the
deterministic `lint.sh` cannot do. It is **scoped** (never the whole wiki) and **reversible**: nothing
lands without the owner's say-so, and every applied edit is one revertable commit. No model writes to the
wiki on a hook; git is the audit trail. See the Staleness policy in the wiki's `KNOWLEDGE.md`.

**Ask the owner only what only the owner knows.** The wiki's pages are mostly written by agents, so a
checkbox per agent-sourced fact asks the owner to re-verify what the evidence already settled, and the
owner often cannot. What the owner alone knows is the current state of their world (what is cabled,
installed, in use, planned), which no file records until someone writes it down. Hence three lanes.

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
`missing-page` | `weak-crosslink` | `broken-source` | `data-gap`), the **current** claim (quoted) and the **proposed** change
(exact new text, or "create concepts/x.md"), a **rationale** (cite the source/contradicting page), a
one-word **confidence**: confirmed / reported / inferred / unconfirmed, the **evidence** (`evidence:
<token>`: the URL, commit id, or file path and line the claim rests on, read this pass), and a **lane**.
Every `contradiction` finding also
carries a **classification**, exactly one of: `genuine-contradiction` (two wiki pages disagree about the
same fact at the same time) · `version-difference` (both were true, at different times; the world moved) ·
`scope-difference` (both true, over different populations/conditions) · `terminology-difference` (same
fact, different words) · `unresolved-uncertainty` (not enough evidence to call it either way) — plus a
one-line reason for the call. **A page that disagrees with its own primary source is not a
contradiction**: it is a correction, kind `stale-superseded`, and the source settles it (a wrong count
against the source table, a wrong claim against the issue's timeline). `contradiction` is for two wiki
pages that disagree, where no artifact read this pass settles which is right.

**Lane: the first rule that matches wins.**
1. **ask** — the claim is about present-tense state outside any file (test: could it be false tomorrow
   with no file changing? cabling, what is in use or installed, a device's role, plans, preferences), or
   the only evidence for a fact edit is a wiki page. A fact about files or settings on this machine,
   outside the wiki, that a read or a command can settle this pass (a folder still exists, a setting's value)
   is checked, not asked: the file or setting read is its evidence, cited by absolute path.
   **A wiki page is never the evidence for a fact edit**: it may itself be a stale snapshot. One
   question per fact, not per page. Two wiki pages that disagree about a plan or the owner's state
   (one page plans a step another says was dropped) are one such fact:
   a question that quotes both pages, each claim with its date;
   it keeps its classification on the question, and it is not also a proposal.
2. **apply** — all three hold: the evidence is a primary artifact read this pass (a repo file at HEAD, a
   commit, a staged source, a fetched URL) and it is the authority for the claim; the kind is
   `broken-source`, `stale-superseded`, `version-difference`, or `weak-crosslink` with a quoted sentence;
   and the change is bounded (replace a claim or a source line; no retitle, no dropped section, no new page).
   A weak-crosslink is applied only when a primary artifact shows the two pages share the subject;
   the quoted sentence alone is a wiki page, which the evidence check refuses, so that link is a
   proposal. On a dated record (an analysis, note or
   decision that reports a moment), a superseded claim keeps its text and gets a dated note after it
   ("Since 2026-12-05: …", with the evidence): replacing it would rewrite what was true then.
3. **propose** — everything else: `genuine-contradiction`, anything below `confirmed`, rewrites, retitles,
   `missing-page`, scope/terminology/uncertainty calls.

A scoped page marked `(nav-only)` in the scope list (only indexes and landmarks link to it, whichever
rule brought it in) gets one extra question, asked before it can be recorded as holding:
which content page's text already discusses its subject (a journal or archive page is navigation here, as in the lint)? Look first at the pages it links to, then
`wiki-query` its title. If one does, the finding is a `weak-crosslink` on **that** page,
even when that page is outside the scope (the one exception to not expanding it): quote the sentence
and put the link there, in the sentence; the finding is routed by the lane rules like any link.
The nav-only page holds only once that link is applied: while it is proposed, or if it is struck,
the page stays `unchecked`. If none does, the page holds as standalone (say so in its quote line). Never propose a bare "Related:"/"See also" line: a forced link is worse than none.
For every scoped page with **no** finding, the subagent returns it as **holds**, with one short quote
of the page's central claim and the primary evidence that supports it now (`evidence: <token>`).
No evidence, no "holds": "nothing contradicts it" is not evidence, and neither is another wiki page: such a page is `unchecked`. A page whose
central claim is the owner's current state never holds on the agent's word: it becomes a question.

### A2b. Extension review steps
An extension's section in the wiki's `AGENTS.md` (between its marker lines) may add a review step
here, with its own finding kind and how Phase B applies it. Run each such step with the same
subagent and put its findings in the same log.

### A3. Write the reflection log (the reversible artifact)
Write to `analyses/reflection-YYYY-MM-DD.md` (do NOT touch target pages). Frontmatter `type: analysis`,
`title`, `generated`, `sources:` = the scope list. Put quoted text that contains a markdown link
in a code span: its links are relative to the target page, not to `analyses/`, and the gate would read them as
broken. The body has these headings, in this order (omit an empty one):

- `## Applied from sources` — one checkbox per apply-lane edit: page, current, proposed, why, and
  `evidence: <token>` on the item's line.
- `## Questions for the owner` — at most 3 per pass, one per fact, each about the world, carrying the
  wiki's claim and its date. Say what the thing is and when it happened, in words that need no wiki
  context: the owner may not recognise a page's name or something an agent did on their behalf ("two
  public posts announcing the SPD-SX kit tool, recorded as posted 2026-07-09 on r/edrums and VDrums", not
  "the launch posts"). Always allow "I don't know what this is"; that answer is information too (the
  record may be wrong). E.g. "The wiki says the Circuit Tracks has been the rig's clock master since
  2026-07-22 (rig page, last updated 2026-09-30). Still true? yes / no, it is now ___ / in flux / not
  sure". Below each, the pages that state the fact. More than 3: keep the rest for the next pass.
- `## Proposals` — one checkbox per propose-lane edit, grouped by page. Group contradiction findings by
  **classification**: `genuine-contradiction` and `version-difference` get a normal edit-proposal checkbox
  each; `scope-difference`, `terminology-difference`, and `unresolved-uncertainty` are listed under their
  own sub-headings, unchecked and with no proposed edit, for the user to judge. A contradiction
  about a plan or the owner's state is under Questions instead (lane rule 1), with its classification.
- `## Checked, still holds` — one line per holds page with its quote and `evidence: <token>`. Holds
  ride on the applied lane's "go" (the evidence check, not the owner, vouches for them); the owner is
  never asked to tick them one by one.

Check the evidence before writing anything further:
```bash
bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/reflect-log-check.py" "$WIKI_ROOT/analyses/reflection-YYYY-MM-DD.md" "$WIKI_ROOT"
```
Each `REFLECT-EVIDENCE` line is an item with no evidence or with a wiki page as its evidence: move it to
Questions (owner state) or Proposals (anything else), or drop a holds item to `unchecked`, until the check
passes. Add a line to `analyses/index.md`, run the lint (green), and commit ("Propose reflection edits
YYYY-MM-DD"). Nothing in the wiki has changed yet.

### A4. Report and ask
In one message: the log's path; the **Applied from sources** edits as a short list (page, old → new,
evidence) and the number of holds it will record; the **questions**, numbered; and each **proposal** in
plain words: what is on the page now, what would change, and why it needs the owner (a rewrite of the
page's conclusion, a retitle, two pages that disagree). Never present a proposal by its finding kind
alone, and never as a list the owner must decode. Ask for one "go" for the applied lane and holds (the
user may strike items) and for answers to the questions. Then end the turn: write
nothing for the questions until they are answered. The wiki's Stop hook may commit and push at the end of
a turn, so there is no window between writing and publishing: the "go" comes before the edits are written.

With a question tool (Claude Code's AskUserQuestion), put the questions in one call, the "go" first. In a
plain chat (Codex), number them in the final message. Non-interactive (`claude -p`, `codex exec`, a
scheduled run): stop after A3; the questions wait in the log, and nothing is guessed.

**Small pass (inline):** when the pass has at most 5 proposals (applied edits, holds and questions do
not count) and no `genuine-contradiction`, skip the log: show everything in chat
and ask once. On the user's yes, apply as Phase B does. Larger passes and genuine contradictions keep the log.

## Phase B — APPLY
When the user says go (applied lane), answers questions, or ticks proposals:
1. Read the reflection log. Act on **Applied from sources** items the user did not strike, on answered
   questions, on **Proposals** checked `- [x]`, and on every holds line (they ride on the go). Run `reflect-log-check.py` again; a
   failing item is not applied.
2. Commit the applied lane **on its own** ("Reflect YYYY-MM-DD: N source-settled edits"), with
   `wiki-commit`, and report its id and the undo: `git revert <id>`, or `git checkout <id>^ -- <page>`
   for one page. Then the answers and ticked proposals in a second commit ("Apply confirmed reflection
   edits YYYY-MM-DD"). The skill commits; do not rely on a Stop hook (Codex has none).
   Note HEAD before writing a lane and commit the lane as soon as its edits are written, before
   writing the next lane's: another session's Stop hook may commit whatever is in the tree. If
   `git log <noted HEAD>..HEAD` then shows any commit besides yours, or `wiki-commit` reports nothing
   to commit, the hook took the edits, or some of them: name those commits, say the lane is no
   longer separately revertable, and stop before writing the next lane until the owner says how to
   go on.
3. For each edit: edit the target page. `stale-superseded` → on a dated record, keep the claim and add
   a dated note after it (A2, rule 2); elsewhere follow the supersede convention (replace the claim;
   if the old version matters, move it to `archive/` with a status token + a relative-md pointer to the
   successor). `missing-page` → create it (OKF frontmatter + `sources:`) and link it. An edit is a
   meaningful change: move the page's `generated` with `wiki-fm stamp <page>`, and do not also record
   `verified` for it (OKF 5.2-5.3: a verification counts only for text that existed when it was made,
   and the run that wrote the text does not verify it).
4. **An answer lands on the fact's home page only**: the one page that owns it (a rig or setup page, the
   entity itself). Write it there, attributed inline ("<owner>, YYYY-MM-DD"), with a prose `sources:`
   entry. Other pages that stated the fact point to the home page instead of repeating it, so the fact
   cannot go stale in several places; a dated record keeps its statement and gets the pointer as a
   dated note after it. "In flux" is an answer: say so on the home page and set OKF
   `stale_after:` on it for a near re-check. An answer is not a review of the page: never `--by human:`.
5. For each **holds** line that passed the evidence check: record `wiki-fm set <page> verified=now`.
   The actor stays the process (`okf.actor`): the "go" is not a person reviewing the page, so never
   `--by human:`. Recording it also moves the page's `stale_after:`
   to the next review date (`stale_days` later), so a passed date clears only through a real re-check.
6. For an extension's finding kind, apply it as that extension's `AGENTS.md` section says.
7. Mark each applied item `- [x] APPLIED`, and each answered question with its answer.
8. Run the lint (green) + `stale-source.py` (touched pages should clear).

## Principles
Reversible (nothing lands without the owner's go, answer or tick; the applied lane is its own commit) ·
scoped (never a whole-wiki sweep) · subagent isolation (only findings return) · evidence before trust (a
primary artifact, never another wiki page; checked by `reflect-log-check.py`) · ask only what only the
owner knows, few and plainly · one home per fact · one-word confidence, no decay math; supersede, never
age-expiry.
