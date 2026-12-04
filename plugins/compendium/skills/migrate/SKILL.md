---
name: migrate
description: >-
  Bring an existing wiki on an older engine (any earlier llm-wiki-plugin or compendium version)
  up to this one on a git branch, then check nothing was lost with a verification report the
  user reads before merging. Use when session start or wiki-vendor says the engine is old,
  when the user says "migrate my wiki", "upgrade the wiki", "move my work wiki to compendium",
  or after installing compendium over an old wiki.
---

# migrate: upgrade a wiki on a branch, then verify

Every step runs `wiki-migrate`, a deterministic script; you orchestrate and report. Nothing is
merged by you: the user reads the report and merges the branch. Run every command exactly as
written, with the wiki's path in place of `<wiki>` (the plugin's configured root
`${user_config.WIKI_ROOT}`, else `$WIKI_ROOT`, else `~/wiki`; confirm it with the user first):

```bash
M() { bash "${CLAUDE_PLUGIN_ROOT}/hooks/wiki-python.sh" "${CLAUDE_PLUGIN_ROOT}/bin/wiki-migrate" "$@"; }
```

## 1. Check (read-only)
`M check <wiki>`. Show the user its lines: the engine era, page and type counts, legacy fields,
pages a YAML parser rejects, the extensions the wiki lists, and the plan. It prints counts and labels only,
so it is safe to paste even from a work machine. If the working tree is not clean, stop: the
user commits or discards first. Ask: "Migrate on a branch now? Nothing is merged until you have
read the report."

## 2. Start
`M start <wiki> --worktree` creates `migrate/<date>` in a new linked worktree beside the wiki
and records the base commit. It prints `dir=<path>`: from here on, run every command (setup,
apply, verify) on that path, written `<dir>` below. The wiki's own checkout keeps its branch,
files and gate, so an editor, Obsidian or another agent session using it is not disturbed.
Use plain `M start <wiki>` (branch switched in place, `<dir>` is `<wiki>`) only if the user
asks for it.

## 3. Add-ons, only if the user uses one
Core ships no add-on. If the wiki used a feature an older engine carried (for example work
tracking) and the user wants to keep it, ask them to install that add-on and run its own setup
on `<dir>` now, with `WIKI_CORE_LIB="${CLAUDE_PLUGIN_ROOT}/hooks"` set. Otherwise `apply`
removes the old engine's copies of those files (unedited ones only; an edited one is kept and
named) and the feature stops; its pages stay as ordinary pages.

## 4. Apply
`M apply <dir>`: refreshes the engine, then converts frontmatter to OKF v0.3 names
(`timestamp` → `generated`, `reviewed` → `verified`, `synthesized_from` → `sources`), one commit
each, through the wiki's own commit gate. If the gate refuses, show the user what it named. Fix
only what it names, then run apply again: it commits the fix itself under the migration's
subject. Do not commit by hand: a commit under any other subject counts as an edit to every
converted page, and verify's lint check then fails. Never use `--no-verify`. Apply runs only on
the migration branch.

## 5. Verify
`M verify <dir>` (add `--max-lint-seconds N` on a large wiki if the user wants a bound). Show
the report table exactly as printed. Every row must be PASS. A FAIL is a finding, not something
to fix quietly: show its detail lines, explain it, and stop. Do not merge, and do not edit pages
to make a check pass.

## 6. Hand over
Say: "All checks passed on branch `migrate/<date>`. To keep it:
`git -C <wiki> merge --ff-only migrate/<date> && git -C <wiki> worktree remove <dir>`. To drop
it: `git -C <wiki> worktree remove --force <dir> && git -C <wiki> branch -D migrate/<date>`."
Run neither yourself. Merge fast-forward only: a squash merge rewrites the migration's commits
under a new subject, and every converted page then looks edited. If the merge refuses because the wiki gained commits since start, drop
the branch and migrate again from step 1: the steps are deterministic and take minutes. (With
an in-place start, `<dir>` is `<wiki>`: keep it by checking out the previous branch, then the
same `merge --ff-only`.) The report is also saved in the worktree's git directory as
`compendium-migrate-report.md`.
