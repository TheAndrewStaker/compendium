---
name: brief
description: >-
  Brief the user on one initiative before any work starts, from the wiki's recorded facts plus a
  read-only check of what can have changed on its own. Use at the start of a resumed or launched
  session, when the user says "brief me", "where does X stand", "catch me up on X", or /brief
  [initiative]. Read-only until the user picks what to take.
---

# Brief

A briefing is read-only. Nothing is edited, posted, committed or started until the user says which
thing to take; they may want to discuss the briefing first.

## Steps

0. **Wiki root and payload.** The wiki root is the path session start printed as `wiki root:`
   (else `$WIKI_ROOT`, else `~/wiki`); write it into the commands below as `<wiki>`. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/hooks/wiki-python.sh" "${CLAUDE_PLUGIN_ROOT}/bin/worktrack" status --root "<wiki>"`;
   if it reports the payload behind or not installed, say so in the briefing's first line and
   offer `/worktrack-setup`.
1. **Recorded facts.** Run `bash "${CLAUDE_PLUGIN_ROOT}/hooks/wiki-python.sh" "${CLAUDE_PLUGIN_ROOT}/bin/wiki-brief-facts" --root "<wiki>" [<initiative-slug>]`
   (outside Claude Code, the `bin/wiki-brief-facts` of the add-on checkout). With no slug it resolves
   the open initiative whose `repos:` lists the current repository; if it lists several, ask which.
   It prints the position (`next`), `verify`, waiting state, the position's age, journal lines tagged
   with the slug and commits since the position was written, and commits in each listed repository
   (found under `repos_root` in `wiki.config.json`).
2. **The page.** Read the initiative page it names: open scopes and the dated log entries since the
   position was written.
3. **What can change on its own.** The facts end with `Sources to check` (ids S1, S2, ...),
   `GitHub state` and `Deadline signals`. Check the outside world read-only, in one parallel batch,
   in about 15 seconds; measure, never infer from the page:
   - **GitHub:** the facts already read each listed PR and issue. Look further only at what they
     flag (MOVED, READY NOT QUEUED, a commit `verify:` names that is no PR's head, failing checks).
   - **Chat**, when a chat tool is available and the facts print a `chat search` line (its `how:`
     names the calls): one search for messages mentioning the user since the lookback date, newest
     first, and, for each person the page names as waiting on or asking, one search for messages
     with them; read each listed thread from its root, since the lookback date; resolve a link
     marked ROOT UNKNOWN to its root first (reading a reply as if it were a thread returns
     nothing). Keep what is about this initiative; a new requirement or a date someone gave is
     news even when no registered thread carries it. Read a `watch:` channel only when listed.
   - Nothing beyond the budget: list it as skipped (budget) instead.
4. **A stale position.** When the facts mark the position STALE, treat `next` as a claim to verify,
   not as the state. Say in the first line of the briefing what no longer holds.

## The reply

Short, in this order, with a confidence marker on each claim (confirmed, reported, inferred,
unconfirmed):

- Where it stands.
- What changed since the position was written (messages included).
- Decisions waiting on the user.
- The one step you recommend, with the deadline it serves: the newest dated statement from a
  person (a message, the log) outranks a recorded `deadlines:` entry or a cycle date; give the
  source and its date, and say when no deadline is known. A blocker on a later deadline is not
  this week's step.
- **Checked:** one line per source id: checked (what was new, or nothing new), skipped (why), failed
  (the error), or no tool. A source never read is never reported as quiet.

Then wait.

## After the user picks

- If the position still holds and they confirm it, re-set the same text so the board records the
  re-verification: `bash "<wiki>/hooks/wiki-python.sh" "<wiki>/bin/wiki-fm" set "<wiki>/initiatives/<slug>.md" next="<the same text>"`.
- If it changed, write the new position as a statement of where things are, never as an instruction.
