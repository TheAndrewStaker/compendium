<!-- worktrack:begin (maintained by the work-tracking add-on's setup; edits here are replaced) -->
## Work tracking

- **Work state is initiative frontmatter** (`initiatives/<slug>.md`). Change it with
  `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-fm" set <page> field=value`, which refuses
  what the gate would reject. A "what happened" note that is not a field goes to the day's
  journal with `bash "<wiki>/.wiki/ext/worktrack/journal-append.sh" "<wiki>" "HH:MM · <slug> · <text>"`.
  `STATE.md`'s board is generated: never edit between its markers.
- **When a page is an initiative.** An outcome you own, with an end state that spans sessions
  and state to carry (a next step, a wait, a verification). Anything else is not one: research or
  a plan serving it is an `analysis` linked from it; a sub-part is its scope; a one-session fix is
  a journal line; exploration with no commitment, or work you stop, is an `analysis` you can
  reopen from; a tool kept up with no end date is `maintained` (below). Two pages for one outcome
  merge (the merge-split skill). Statuses: `planning` = shaped, not started · `active` = being
  worked on now (the board flags a `planning` page with recent journal lines; a wait on someone is
  `waiting_on`, not a status) · `parked` = stopped, reopenable · `done` · `maintained`.
- **Use the tools the board lists, and improve them.** The session-start board's "Tools"
  section names the tools this wiki's owner builds and dogfoods, each with the task it serves.
  For that task, use the listed tool, not a one-off script or another tool. When it falls short,
  improve it in its own repository when the task allows, or record the gap on its page (`next`,
  or a journal line naming its slug); never work around it silently. A tool page carries
  `use_for:` (the task, one line); `assignment_status: maintained` marks a tool kept up with no
  end date, which is never ranked or counted as active work.
- **A subagent's report becomes a page first**, then a journal line that points at it.
- **Wrap** (the wrap skill): when an initiative's state changed this session, update its
  frontmatter (`assignment_status`, `next`; `priority` only on the owner's explicit statement this
  session, with `priority_set:` dated), and put a "what happened" note in the journal as above.
- **Reflect, standing aims** (only with an `aims` block in wiki.config.json): the aims section holds
  the owner's long-horizon aims as append-only lines, each
  `- aim:<slug> · <date stated> · <aim> · carried by: <link to an initiative, or none> · reviewed: <date>`,
  a newer line closing an old one with ` · superseded <date>`. Commit and session start check the mechanics. In reflect, give the
  subagent the aims section and the board, and ask for one `aim-review` finding per live aim with
  one verdict: `still-true` · `changed` (propose the replacement line) · `carrier-missing` (name the
  initiative that advances it) · `carrier-finished` (name the successor or `none`). Only the owner
  states an aim. Applying: `still-true` updates that line's `reviewed:` in place; `changed` appends
  the new line under the same id and marks the old one ` · superseded <today>`; the carrier
  verdicts rewrite only `carried by:` and `reviewed:`.
<!-- worktrack:end -->
