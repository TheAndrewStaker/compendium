---
name: wrap
description: >-
  End-of-session wrap-up — synthesize this session's durable findings into the wiki, file
  decisions, update STATE if focus changed, lint, and commit. Use when the user says /wrap,
  asks to wrap up the session, or wants findings filed before ending; offer it (once) when the
  user signals the session is ending ("done for today", "signing off") and findings are unfiled.
---

# Wrap: file the session's durable findings

Conclude this session by filing its **durable** findings into the wiki, then commit. (Routine capture is
already auto-committed each turn by the plugin's Stop hook; this is the synthesis a hook cannot do.) **Wiki root.** The configured root is `${user_config.WIKI_ROOT}`. If that is empty or still reads as a placeholder (no root configured, or a harness that does not fill it in), use `$WIKI_ROOT`, else `~/wiki`. The shell does not carry the configured value, so in the commands below `$WIKI_ROOT` stands for this path: write the path itself into each command. Run Python scripts through `hooks/wiki-python.sh` exactly as written below, never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows (where `python3` may be the Microsoft Store stub).

1. Review what this session did. Separate **durable** findings (decisions, verified facts, syntheses, new
   entities/concepts) from throwaway chatter. Skip the chatter. **Work from the record, not memory**: if the
   context was compacted or cleared this session, session start named the transcript; list the user's own
   turns with `bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/user-turns.py" <transcript>` and
   check each request, answer and decision against what was filed. A summary of a compacted session drops
   exactly the small asks a wrap exists to catch.
2. File the durable items per the wiki's `KNOWLEDGE.md` (Operations + decision routing):
   - **Route by the wiki's declared knowledge topology first** (KNOWLEDGE.md "Local configuration"): a
     finding whose audience is a team goes to that team's home (the repo's committed docs), and the wiki
     gets your view + a pointer page. If no topology is recorded, ask once and record it.
   - a finding or good Q&A → first `wiki-query` its subject: a current page that already owns the answer
     is updated, not duplicated. Otherwise the page's main job picks the type-dir (KNOWLEDGE.md lists
     the wiki's types): a named thing's profile → `entities/`, a reusable idea → `concepts/`, what one
     source said → `notes/`, the current rule, procedure or how-to someone will reopen → `reference/`,
     a dated question, review or measurement with its evidence → `analyses/`. An analysis that adopts
     a rule gets that rule filed in its `reference/` or `concepts/` page too, linked both ways. Add
     `sources:` when there is a source; cross-link with relative md links.
   - decisions → where KNOWLEDGE.md's decision routing sends them (`decisions/<name>.md` by default).
   - **Reconcile claims.** (Where you state ADD, UPDATE, DELETE or NOOP for a page, this is the judgment inside it.) When this session's evidence bears on a load-bearing claim on a page the change touches, judge it: it **supports** the claim (leave it), it **contradicts** it (fix it, naming what it replaced with both dates and both sources), or it shows the claim was **less certain** than stated (lower its confidence word). A source that is silent on a claim leaves it alone. Classify a disagreement with the categories `reflect` uses (`genuine-contradiction`, `version-difference`, `scope-difference`, `terminology-difference`, `unresolved-uncertainty`). For a genuine unresolved conflict keep both accounts beside the claim in one line, `conflict: <source A, date> says ...; <source B, date> says ...`, and never guess which is right. **Precedence:** the controlling primary artifact decides when it settles the point; a passing remark, or an inference from a search that found nothing, is never the later correction of a recorded decision; never rank by confidence word alone.
   - **A failure may be a repeat.** Before filing something that went wrong (lost or stranded work, a
     wrong target, a broken assumption), `wiki-query` it against `decisions/`, `concepts/` and every other content folder the wiki config declares (`content_dirs`). If a page
     already records the same failure, it recurred: add a dated "Recurred" section to that page (a dated
     record gains a section; it is never rewritten), link it from the new note, and say in the summary
     that the earlier safeguard did not hold. A recurrence is worth more to the owner than a new page.
   - **A reusable ruled-out approach** (an action tried, the outcome observed, and an evidence locator such as a commit or a file line) goes in an optional `## Tried and ruled out` section on the page that owns the subject, one line each. Keep the journal or log line as a pointer to it. A result that matters for one session only stays where it goes now.
   - **`STATE.md`:** read its focus block and bring every entry this session touched up to date: done
     items out, the next step in, kept short (durable content belongs in pages). Stale "owner next"
     lines in STATE mislead the next session more than a missing line does.
   - **Look before you file.** Run `bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" <subject>`
     for each item. A concept or entity that already has a page: update that page (one home per fact).
     An analysis, decision or note is a dated record: write a new page and link the earlier one; if it
     replaces the earlier conclusion, set `superseded_by:` and `status: deprecated` on the earlier page.
     Never overwrite a dated record.
   - **Cite it where it belongs.** A new page needs a link *in* from the existing page whose text already covers the same event or subject (an index line only makes it findable): add the link at that sentence. Find it from the pages the new one links to, then `wiki-query` on its title. If no page discusses it, leave it; never add a bare "Related:" line.
   - an extension's section in the wiki's `AGENTS.md` (between its marker lines) may add wrap steps,
     for example recording work state; follow them.
   - a meaningful edit to an existing page moves its `generated` to now (`wiki-fm stamp`; cosmetic link/typo edits move
     nothing; `verified` = re-verification without change). Adding a `sources:` entry you read this
     session and checked the page against: record `verified=now` in the same step, or the page is due a
     re-check the moment it is committed.
   - **One home per fact includes agent memory.** A harness's own memory (Claude Code's auto-memory,
     Codex's) is not a second home for a fact this wiki owns: there, keep a one-line pointer to the page,
     not a copy, so the two cannot drift.
3. Run `bash "$WIKI_ROOT/hooks/lint.sh"`; fix any broken links or unresolved tokens.
   Then run `bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/stale-source.py" --due "$WIKI_ROOT"`. For each RE-CHECK page
   whose source this session changed: re-read the page against the changed source; if it still holds,
   record `wiki-fm set <page> verified=now`; if it does not, fix it (and stamp `generated`) or leave it for `reflect`.
   Never record `verified` without the re-read. Name the RE-CHECK pages you left in the summary.
   Then a **mini re-check:** among the lint's `STALE` pages, take up to 3 whose subject this session
   worked on or learned about. Re-read each against its sources and what the session established: if it
   still holds, record `verified=now`; if not, fix it (stamp `generated`) or name it for `reflect`.
4. Commit the wiki changes with `wiki-commit -m "<message>" <path>...` naming the files this session
   wrote (never `git add` + `git commit`: the index is shared with parallel sessions).
   Then run `git -C "$WIKI_ROOT" status --porcelain -- '*.md'`. Other changes are not yours to commit (the
   user's own edits, or another session's), but they are invisible until someone commits them: name each
   one in the summary and offer to commit it. If the user accepts, commit it the same way and fix whatever
   the commit gate reports (an orphan or unindexed page gets a line in its folder's `index.md`; also a citing link where its
   subject is already discussed, if one exists, which the gate does not require; see "Cite it where it
   belongs").
5. Report a 2-line summary of what was filed, plus any recurrence found, any RE-CHECK pages left open, any
   step you skipped (say so; a skipped step reported is a decision, one not reported is a gap), and any
   uncommitted pages you did not write. It is now safe to end the session.
