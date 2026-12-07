---
name: query
description: >-
  Answer a question from the wiki the right way: consult the index first, use wiki-query to
  locate pages, link-walk, answer WITH citations, and file a good answer back as a page so
  explorations compound. Use when the user asks something the wiki might know, or says "what do
  we know about X", "check the wiki for", "look up in my notes".
---

# Query the wiki (and file the answer back)

The **Query** operation. The point is not just to answer — it is to answer *from* the compounding artifact
and to *grow* it, so the next query is cheaper. **Wiki root.** The configured root is `${user_config.WIKI_ROOT}`. If that is empty or still reads as a placeholder (no root configured, or a harness that does not fill it in), use `$WIKI_ROOT`, else `~/wiki`. The shell does not carry the configured value, so in the commands below `$WIKI_ROOT` stands for this path: write the path itself into each command. Run Python scripts through `hooks/wiki-python.sh` exactly as written below, never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows (where `python3` may be the Microsoft Store stub).

## Steps
1. **Index first.** Read the wiki's `KNOWLEDGE.md` and the relevant `*/index.md` — cheap, and it orients the
   search before any retrieval.
2. **Locate with `wiki-query`** (deterministic lexical search; invoke through the `wiki-python.sh`
   launcher, the same way the hooks are called):
   ```bash
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" <terms>                 # ranked pages, one row each
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --detail <terms>        # plus best line and why matched
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --type concept <terms>  # filter by frontmatter type
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --tag <tag> <terms>
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --path notes/ <terms>   # only pages under a folder
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --since 2026-01-01 <terms>  # dated on or after (frontmatter or git)
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --neighbors <terms>     # pages the top hits link to or from
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --backlinks <page>      # pages that link to <page>
   ```
   The default prints one row per hit (score, path, type, title), safe to pipe. `--detail` adds each
   hit's best-matching line (`L<n> [heading]`), which fields matched which words, and how many matches
   the limit left out, so you can choose what to open; `--json` returns all of it as one object.
   Words are stemmed, so search the topic in your own words, then try a synonym or the page's likely
   title if the first search misses.
3. **Link-walk** from the top hits (relative-md links) to gather the full picture; read the pages, not just
   the catalog rows.
4. **Answer WITH citations** — reference the wiki pages you used as relative-md links, so the answer is
   traceable and the user can correct the source, not just the answer. Then say how far each page
   can be trusted, from one call over the pages you cited:
   ```bash
   bash "$WIKI_ROOT/hooks/wiki-python.sh" "$WIKI_ROOT/bin/wiki-query" --trust <page> <page> ...
   ```
   The command lists the pages most trustworthy first. **When cited pages disagree** and a controlling primary artifact they cite settles it (a repo file, a commit, a staged source), read it and follow it. Only when none does, prefer them
   in that order (a current `stable` page, then the higher tier, then not stale, then the later
   `generated`), say in the answer that they disagree and which one you followed, and do not blend
   the two claims into one. A page shown "verified ..., before its last change" was checked, then
   edited: say its check no longer covers the current text.
   End the answer with a **Pages used** list, one line per page: its tier (`unverified`,
   `machine-confirmed`, `human-reviewed`), its status, and `STALE` when shown. Do not judge tiers
   yourself: a verification older than the page's last change no longer counts, and the command
   applies that rule. If a cited page is `deprecated` or `STALE`, or `hooks/stale-source.py --due`
   lists it as RE-CHECK, say so in the answer itself, not only in the list. For "what is stale or
   unverified" questions use `--stale` / `--unverified` (no query terms) instead of reading
   frontmatter by hand.
5. **File it back.** If the answer is a genuine synthesis (not already a page), fold it into the page
   that already owns the subject, or write a new page whose type follows its main job (KNOWLEDGE.md
   lists the wiki's types): a current rule, procedure or how-to someone will reopen is a `reference/`
   page, a dated investigation with its evidence an `analyses/` page. Give it `sources:` if there was a source,
   cross-linked, and cited from the page whose text covers the subject (a link at that sentence, not a
   bare "Related:" line; none if no page discusses it). Folding into an existing page is a meaningful edit — move that page's `generated` to
   now (`wiki-fm stamp`; cosmetic edits move nothing; `verified` = re-verification only). Add an index row, run `bash "$WIKI_ROOT/hooks/lint.sh"`, commit. This is the compounding
   move — the cheapest big win in the whole system. Respect the wiki's declared knowledge topology
   (KNOWLEDGE.md "Local configuration"): an answer whose audience is a team belongs in the team's own home,
   with a pointer page here.

## If query keeps missing
When `wiki-query` returns nothing for a fact you know exists (or later file), note it — a systemic pattern of
misses is the signal to add aliases/cross-links, fix an index, or (only past ~100 sources / when the index
stops fitting one read) consider adding semantic retrieval. Until then, agentic search + the catalog suffice.
