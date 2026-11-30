# Installing llm-wiki-plugin (instructions for an agent)

A person asked you to set them up with this plugin. Follow these steps in order. Ask before each step
that changes their machine, and report the result of every command; never assume one succeeded.

## 1. Find out what to install

- Which harnesses do they use? Check with `command -v claude` and `command -v codex`; install for each
  one present that they want.
- Where should the wiki live? Ask. The default is `~/wiki`. Use an absolute path, expanding `~`.
- On Windows: check `git --version` and `python --version` (or `py --version`) from Git Bash. Both
  are required; run every command below in Git Bash.
- Which version? Default to the latest release tag (`git ls-remote --tags
  https://github.com/TheAndrewStaker/llm-wiki-plugin`); use `main` only if they ask for the newest
  commits.

## 2. Claude Code

```sh
claude plugin marketplace add TheAndrewStaker/llm-wiki-plugin#<tag>
claude plugin install llm-wiki-plugin@llm-wiki-plugin
echo '{"WIKI_ROOT":"<absolute wiki path>"}' | claude plugin configure llm-wiki-plugin@llm-wiki-plugin --values-stdin
```

Check: `claude plugin details llm-wiki-plugin@llm-wiki-plugin` lists 10 skills and 4 hooks.

## 3. Codex

```sh
codex plugin marketplace add TheAndrewStaker/llm-wiki-plugin --ref <tag>
codex plugin add llm-wiki-plugin@llm-wiki-plugin
```

Codex plugins have no settings, so the wiki path comes from the shell. With their permission, add
`export WIKI_ROOT="<absolute wiki path>"` to the startup file their login shell reads (for zsh,
`${ZDOTDIR:-$HOME}/.zshenv`; for bash, `~/.bash_profile`), once, without changing anything else in the file.

Check: `codex plugin list` shows `llm-wiki-plugin@llm-wiki-plugin` as installed and enabled.

## 4. Hand over

Tell them to restart the harness, then say "set up my wiki" in a new session: the `wiki-setup` skill
scaffolds the wiki and wires its `AGENTS.md` contract into their instructions. Updates:
`/plugin marketplace update llm-wiki-plugin` in Claude Code, `codex plugin marketplace upgrade
llm-wiki-plugin` in Codex; a pinned tag stays put until they re-add the marketplace at a newer one.
