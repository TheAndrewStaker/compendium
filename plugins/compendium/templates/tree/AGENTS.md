# Knowledge wiki: agent contract

This directory is a compounding knowledge wiki: markdown with YAML frontmatter, versioned in git
(the Karpathy LLM-Wiki pattern, Google OKF format). Its root is the directory that holds this file;
below, `<wiki>` means that path. Run the Python commands through `<wiki>/hooks/wiki-python.sh` as written,
never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows.

- **Consult it first.** On any question the wiki might answer, read `<wiki>/KNOWLEDGE.md` (the entry
  map and conventions), search with `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-query" <terms>`, and cite the pages you
  used.
- **Use the skill for its task.** Each carries steps this contract does not repeat, so invoke it
  instead of working from `KNOWLEDGE.md` by hand: a source to add (article, PDF, book, news or
  regulation) → `ingest-source` · a meeting transcript → `meeting-notes` · a question to answer
  and file back → `query` · a page to fact-check → `audit` · two pages for one thing, or one page
  for two → `merge-split` · a staleness pass → `reflect` · end of session → `wrap`.
- **File durable findings as pages as you go**, in the folder for their type, each linked from that
  folder's `index.md`. The commit gate refuses a page that nothing links to. The `wrap` skill files
  what is left at the end; if the user signals they are finishing and has not run it, offer it once.
- **Change frontmatter with** `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-fm" set <page> field=value`:
  it writes atomically and keeps `generated` current; `verified=now` records a re-check; after a
  body edit run `wiki-fm stamp <page>`. The commit gate judges the result.
- **Commit with** `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-commit" -m "<message>" <path>...`, naming the files you
  wrote; never `git add` plus `git commit`, since other sessions share the index.
- **Write pages to be reread cold.** Concise and plain, but self-contained: name the subject in
  full, define a term or abbreviation on first use, say why as well as what, give dates as dates,
  and never lean on the session that wrote it ("as discussed", "the fix above"). Length follows
  content; do not pad. `KNOWLEDGE.md` may list the owner's writing preferences.
- **Sources are copied in, never dropped in.** Stage a source with `hooks/stage-source.py`; nothing
  else writes to `sources/`. A file over `large_file_mb` goes to the gitignored `sources-media/`
  with `--media` (it moves the file; ask first), and its text is staged instead.
- **A subagent's report becomes a page first**; link it from where the work is tracked.
- **Follow `KNOWLEDGE.md`:** `type:` frontmatter, relative links (never `[[wikilinks]]` to existing pages), link instead of duplicating,
  supersede instead of deleting.

Extensions add their own rules below, between their marker lines; their setup maintains them.
