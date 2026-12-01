---
name: wrap
description: >-
  End-of-session wrap-up — synthesize this session's durable findings into the wiki, file
  decisions, update STATE if focus changed, lint, and commit. Use when the user says /wrap,
  asks to wrap up the session, or wants findings filed before ending.
---

# Wrap: file the session's durable findings

Conclude this session by filing its **durable** findings into the wiki, then commit. (Routine capture is
already auto-committed each turn by the plugin's Stop hook; this is the synthesis a hook cannot do.) **Wiki root.** The configured root is `${user_config.WIKI_ROOT}`. If that still reads as a placeholder (no root configured, or a harness that does not fill it in), use `$WIKI_ROOT`, else `~/wiki`. The shell does not carry the configured value, so in the commands below `$WIKI_ROOT` stands for this path: write the path itself into each command. Run Python scripts through `hooks/wiki-python.sh` exactly as written below, never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows (where `python3` may be the Microsoft Store stub).

1. Review what this session did. Separate **durable** findings (decisions, verified facts, syntheses, new
   entities/concepts, refined open-asks) from throwaway chatter. Skip the chatter.
2. File the durable items per the wiki's `KNOWLEDGE.md` (Operations + decision routing):
   - **Route by the wiki's declared knowledge topology first** (KNOWLEDGE.md "Local configuration"): a
     finding whose audience is a team goes to that team's home (the repo's committed docs), and the wiki
     gets your view + a pointer page. If no topology is recorded, ask once and record it.
   - analysis / good Q&A → a page in the right type-dir (`analyses/` / `concepts/` / `entities/` / `notes/`),
     with `synthesized_from:` when there is a source; cross-link with relative md links.
   - decisions → `decisions/<name>.md`; open asks you owe someone → `open-asks/<who>.md`.
   - if an initiative's state changed, update ITS frontmatter (`assignment_status`, `next`; `priority` only
     on the wiki owner's explicit statement this session, with `priority_set:` dated). `STATE.md` is generated from
     this frontmatter (`hooks/board.py`) and is never hand-edited; a durable "what happened" note that isn't
     a frontmatter field goes to `journal/YYYY-MM-DD.md` via `hooks/journal-append.sh` (never Write/Edit the
     journal file directly — two sessions appending in the same second must not race).
   - link, don't duplicate.
   - a meaningful edit to an existing page bumps its `timestamp:` to today (cosmetic link/typo edits bump
     nothing; `reviewed:` = re-verification without change).
3. Run `bash "$WIKI_ROOT/hooks/lint.sh"`; fix any broken links or unresolved tokens.
   Then run `bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/hooks/stale-source.py" --due "$WIKI_ROOT"`. For each RE-CHECK page
   whose source this session changed: re-read the page against the changed source; if it still holds,
   set `reviewed:` to today; if it does not, fix it (and bump `timestamp:`) or leave it for `reflect`.
   Never bump `reviewed:` without the re-read. Name the RE-CHECK pages you left in the summary.
4. Commit the wiki changes with `wiki-commit -m "<message>" <path>...` naming the files this session
   wrote (never `git add` + `git commit`: the index is shared with parallel sessions).
   Then run `git -C "$WIKI_ROOT" status --porcelain -- '*.md'`. Other changes are not yours to commit (the
   user's own edits, or another session's), but they are invisible until someone commits them: name each
   one in the summary and offer to commit it. If the user accepts, commit it the same way and fix whatever
   the commit gate reports (an orphan or unindexed page gets a line in its folder's `index.md`).
5. Report a 2-line summary of what was filed, plus any RE-CHECK pages left open and any uncommitted pages
   you did not write. It is now safe to end the session.
