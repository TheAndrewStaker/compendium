# Knowledge wiki: agent contract

This directory is a compounding knowledge wiki: markdown with YAML frontmatter, versioned in git
(the Karpathy LLM-Wiki pattern, Google OKF format). Its root is the directory that holds this file;
below, `<wiki>` means that path. Run the Python commands through `<wiki>/hooks/wiki-python.sh` as written,
never a bare `python3`: the launcher finds a real Python 3 on macOS, Linux and Windows.

- **Consult it first.** On any question the wiki might answer, read `<wiki>/KNOWLEDGE.md` (the entry
  map and conventions), search with `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-query" <terms>`, and cite the pages you
  used.
- **File durable findings as pages** in the folder for their type, each linked from that folder's
  `index.md`. The commit gate refuses a page that nothing links to.
- **Change frontmatter with** `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-fm" set <page> field=value`:
  it bumps `timestamp:` and refuses what the gate would reject.
- **Commit with** `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-commit" -m "<message>" <path>...`, naming the files you
  wrote; never `git add` plus `git commit`, since other sessions share the index.
- **A subagent's report becomes a page first**; link it from where the work is tracked.
- **Follow `KNOWLEDGE.md`:** `type:` frontmatter, relative links, link instead of duplicating,
  supersede instead of deleting.

Extensions add their own rules below, between their marker lines; their setup maintains them.
