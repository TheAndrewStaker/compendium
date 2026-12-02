# Installing compendium (instructions for an agent)

A person asked you to set them up with this plugin. Follow these steps in order. Ask before each step
that changes their machine, and report the result of every command; never assume one succeeded.

## 1. Find out what to install

- Which harnesses do they use? Check with `command -v claude` and `command -v codex`; install for each
  one present that they want.
- Where should the wiki live? Ask. The default is `~/wiki`. Use an absolute path, expanding `~`.
- On Windows: check `git --version` and `python --version` (or `py --version`) from Git Bash. Both
  are required; run every command below in Git Bash.
- Do they track work in the wiki (initiatives, a generated board, an owner queue, a journal)?
  If so, also install the `compendium-worktrack` add-on below. It has no hooks and adds no cost
  to a session.
- Which version? Default to the latest release tag (`git ls-remote --tags
  https://github.com/TheAndrewStaker/compendium`); use `main` only if they ask for the newest
  commits.

## 2. Claude Code

```sh
claude plugin marketplace add TheAndrewStaker/compendium#<tag>
claude plugin install compendium@compendium
echo '{"WIKI_ROOT":"<absolute wiki path>"}' | claude plugin configure compendium@compendium --values-stdin
```

Installing interactively (`/plugin install`) asks for the same setting, shown as **Wiki folder (optional, press Enter to skip)**. Tell the user to leave it
empty (that means `~/wiki`) unless their wiki already lives elsewhere; the folder need not exist yet, and it must not be
their project or Claude Code folder.

Check: `claude plugin details compendium@compendium` lists 9 skills and 3 hooks (SessionStart,
Stop, SessionEnd).

For work tracking, also run `claude plugin install compendium-worktrack@compendium` (it depends on
`compendium`, so it is installed too if missing). Check: 2 skills (`brief`, `worktrack-setup`) and
no hooks.

## 3. Codex

```sh
codex plugin marketplace add TheAndrewStaker/compendium --ref <tag>
codex plugin add compendium@compendium
```

Codex plugins have no settings, so the wiki path comes from the shell. With their permission, add
`export WIKI_ROOT="<absolute wiki path>"` to the startup file their login shell reads (for zsh,
`${ZDOTDIR:-$HOME}/.zshenv`; for bash, `~/.bash_profile`), once, without changing anything else in the file.

For work tracking, also `codex plugin add compendium-worktrack@compendium`.

Check: `codex plugin list` shows `compendium@compendium` (and the add-on, if chosen) as installed and
enabled. In Codex only the git pre-commit gate and CLI-driven steps run; there are no session hooks.

## 4. Hand over

Tell them to restart the harness, then say "set up my wiki" in a new session: the `wiki-setup` skill
scaffolds the wiki and wires its `AGENTS.md` contract into their instructions. With the add-on,
then say "set up work tracking" (the `worktrack-setup` skill). Updates:
`/plugin marketplace update compendium` in Claude Code, `codex plugin marketplace upgrade
compendium` in Codex; a pinned tag stays put until they re-add the marketplace at a newer one.
