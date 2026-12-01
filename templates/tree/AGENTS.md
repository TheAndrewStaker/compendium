# Knowledge wiki: agent contract

This directory is a compounding knowledge wiki: markdown with YAML frontmatter, versioned in git
(the Karpathy LLM-Wiki pattern, Google OKF format). Its root is the directory that holds this file;
below, `<wiki>` means that path. On Windows, run the Python commands with `python` (or `py`) if `python3` is not a real
interpreter.

- **Consult it first.** On any question the wiki might answer, read `<wiki>/KNOWLEDGE.md` (the entry
  map and conventions), search with `python3 "<wiki>/bin/wiki-query" <terms>`, and cite the pages you
  used.
- **File durable findings as pages** in the folder for their type, each linked from that folder's
  `index.md`. The commit gate refuses a page that nothing links to.
- **Work state is initiative frontmatter** (`initiatives/<slug>.md`). Change it with
  `python3 "<wiki>/bin/wiki-fm" set <page> field=value`, which refuses what the gate would reject. A
  "what happened" note that is not a field goes to the day's journal with
  `bash "<wiki>/hooks/journal-append.sh" "<wiki>" "HH:MM · <slug> · <text>"`. `STATE.md` is a
  generated board: never edit it.
- **Open an initiative only for an outcome you own** with an end state that spans sessions; research
  for one is an analysis linked from it, a part of one is its scope (`KNOWLEDGE.md`, "When a page is an
  initiative").
- **Commit with** `python3 "<wiki>/bin/wiki-commit" -m "<message>" <path>...`, naming the files you
  wrote; never `git add` plus `git commit`, since other sessions share the index.
- **A subagent's report becomes a page first**, then a journal line that points at it.
- **Follow `KNOWLEDGE.md`:** `type:` frontmatter, relative links, link instead of duplicating,
  supersede instead of deleting.
