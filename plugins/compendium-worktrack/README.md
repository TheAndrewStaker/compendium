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
- **GitHub issues** (`worktrack issues`, needs `gh`): every initiative mirrored to a GitHub
  issue, the wiki the source of truth. A sync creates the issue an initiative lacks (its ref is
  written back to `issues:`), keeps its title, a pinned status comment, an `initiative` label and
  its open/closed state matching the page, and never writes GitHub content into the wiki. It
  reads the committed wiki only, never creates a second issue for an initiative, and skips with
  a report anything ambiguous (an unreadable `issues:`, a shared hub, an issue body with broken
  markers, an issue someone else opened, a public repo). After
  `worktrack issues --enable` (per clone) every commit that changes an initiative syncs in the
  background, from any client;
  session start reports drift and failures from a cache, with no network.

It registers no hooks: core runs it as an extension, so a wiki without it runs none of its code. Install
`compendium-worktrack@compendium`, then say "set up work tracking" (the `worktrack-setup` skill).
The design intent is in the repository's [AGENTS.md](../../AGENTS.md#project-intent).
