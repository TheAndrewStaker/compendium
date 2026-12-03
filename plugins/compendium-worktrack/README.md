# compendium-worktrack

**Work state is data, checked like pages.** An optional add-on to
[compendium](../../README.md) that keeps the state of your work in the wiki, where it survives
sessions, agents and machines, not in chat history.

- **Initiatives:** an outcome you own that spans sessions, one page each in `initiatives/`, with
  its state in frontmatter (`assignment_status`, `next`, `waiting_on`, `priority`). The commit gate
  validates it; `wiki-fm set` refuses a change the gate would reject.
- **A generated board** in `STATE.md`, ranked from initiative frontmatter, so it cannot drift from
  them. Never edit between its markers.
- **An owner queue** (`open-asks/`) for what needs you, which expires what no longer does into the
  archive, visibly and reversibly.
- **A journal** of one-line "what happened" notes, and a **log guard** that notices a session that
  did work elsewhere without leaving a trace in the wiki.
- **`brief`**: start a session on one initiative from its recorded facts plus a read-only check of
  what changed on its own.
- **GitHub issues** (`worktrack issues`, needs `gh`): list an initiative's issues in its
  `issues:` frontmatter, and session start names where the wiki and GitHub disagree (a done
  initiative with an open issue, an active one whose issues are all closed) and your open issues
  no initiative claims. `--push --apply` writes each live initiative's state into its first
  issue's body between markers, so the issue mirrors the page; nothing is opened or closed.

It registers no hooks: core runs it as an extension, so a wiki without it pays nothing. Install
`compendium-worktrack@compendium`, then say "set up work tracking" (the `worktrack-setup` skill).
The design intent is in the repository's [AGENTS.md](../../AGENTS.md#project-intent).
