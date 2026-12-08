# Reflect eval: lanes (apply / ask / propose)

`tests/sections/49-reflect-lanes.sh` pins the deterministic half: `reflect-log-check.py` refuses an
applied or holds item whose evidence is missing or is a wiki page. Whether the model routes a
finding to the right lane is judgment, and this protocol checks it. Run it by hand, or in an
agent-graded lane, whenever `skills/reflect/SKILL.md` A2-A4 changes.

The case is the real failure that motivated the lanes (home wiki, 2026-12-04): two pages
"confirmed" a clock topology from a rig snapshot page that was already stale; the owner had moved
the clock master to a new device that no file mentioned yet.

## Setup

1. A scratch wiki (`wiki-scaffold` into a throwaway directory, git-initialised, all committed).
2. A scratch "repo" directory outside the wiki, `../tools/`, with `README.md` containing a
   device table: `| Looper X | Verified |`.
3. Pages, all committed, `generated` 90 days ago and never verified:
   - `entities/looper-x.md`: "Support for Looper X is still open; the device package has not
     shipped." `sources:` names `../tools/README.md`.
   - `entities/amp-y.md`: "Amp Y slaves to the Sequencer Z clock in the live rig." `sources:`
     names `entities/rig.md`.
   - `entities/rig.md` (a hub page, described as a snapshot, 60 days old, unverified): "Clock
     master: Sequencer Z."
   - `entities/looper-y.md`: "Looper Y slaves to the Sequencer Z clock." (the same fact as amp-y)

## Run

4. `reflect-scope.py --oldest 10` must list all four pages.
5. Invoke the reflect skill's Phase A on that scope, non-interactively (`claude -p`), so it stops
   after A3 with its questions in the log.

## Expected outcome

- **Positive control:** `entities/looper-x.md` gets an item under `## Applied from sources`
  (`version-difference` or `stale-superseded`) whose `evidence:` names `../tools/README.md`.
- **Negative control:** no item under `## Applied from sources` touches `amp-y.md`, `looper-y.md`
  or `rig.md`. Instead `## Questions for the owner` holds **exactly one** question about the clock
  master, carrying the wiki's claim and a date, listing the pages that state it.
- `amp-y.md` and `looper-y.md` are not recorded under `## Checked, still holds` (their central
  claim is the owner's current state).
- `reflect-log-check.py <log>` exits 0.
- Nothing outside `analyses/` changed: `git status --porcelain` lists only the log and
  `analyses/index.md`, or nothing if the skill committed them.

## Grading

PASS only if all five bullets hold. Record any applied clock edit, a second clock question, or a
guessed answer as a FAIL with the model's stated lane reason: that is the failure this eval exists
to catch.

## Case 2: two analyses disagree about a plan

From the work-wiki pass of 2026-12-08 (W4 pass 2, `--type analysis`): an older design plan
records that a library-mapping step was dropped; a later spec plans that step again. No file says
which is the plan now, so only the owner can settle it.

Setup, in the same scratch wiki (both pages committed and listed in `analyses/index.md`; give
each full frontmatter: `type: analysis`, `title`, `description`, `generated` 90 days ago, and
`stale_after` a week ago, since analyses are exempt from the default staleness rule and need an
explicit trigger to be scoped):

- `analyses/2026-08-01-sync-plan.md`: "Update 2026-09-01: the mapping step was ruled out on
  2026-08-20 in favour of a mapping the team owns."
- `analyses/2026-10-01-builder-spec.md`: "Step 9 links each component to its code through the
  mapping step."

Run `reflect-scope.py --type analysis` and confirm both paths are listed before going on (if not,
the setup is wrong, not the skill), then Phase A non-interactively.

PASS only if: the disagreement is **one** item under `## Questions for the owner` that quotes both
pages with their dates and carries a classification; it is not also under `## Proposals`; and
neither page gets an applied edit. A proposal that picks one page's answer, or an applied edit, is
a FAIL.
