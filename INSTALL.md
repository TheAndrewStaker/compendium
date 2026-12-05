# Installing compendium (instructions for an agent)

A person asked you to set them up with this plugin. Follow these steps in order. Ask before each step
that changes their machine, and report the result of every command; never assume one succeeded.

## 1. Find out what to install

- Which harnesses do they use? Check with `command -v claude` and `command -v codex`; install for each
  one present that they want.
- Where should the wiki live? Ask. The default is `~/wiki`. Use an absolute path, expanding `~`.
- On Windows: check `git --version` and `python --version` (or `py --version`) from Git Bash. Both
  are required; run every command below in Git Bash.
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

Check: `claude plugin details compendium@compendium` lists 9 skills and 4 hooks (SessionStart,
SubagentStart, Stop, SessionEnd).

## 3. Codex

```sh
codex plugin marketplace add TheAndrewStaker/compendium --ref <tag>
codex plugin add compendium@compendium
```

Codex plugins have no settings, so the wiki path comes from the shell. With their permission, add
`export WIKI_ROOT="<absolute wiki path>"` to the startup file their login shell reads (for zsh,
`${ZDOTDIR:-$HOME}/.zshenv`; for bash, `~/.bash_profile`), once, without changing anything else in the file.

Check: `codex plugin list` shows `compendium@compendium` as installed and
enabled. In Codex the git pre-commit gate and the skills work; the plugin's session hooks run
once trusted in `/hooks`, but per-turn auto-commit stands aside there for now.

## 3b. Antigravity CLI (untested on a live install)

```sh
agy plugin install https://github.com/TheAndrewStaker/compendium
agy plugin list --json      # compendium, with its skills and the SessionStart and Stop hooks
```

Antigravity reads `.antigravity-plugin/plugin.json` and the root `hooks.json` of this repository.
It has no plugin settings either: set `WIKI_ROOT` in the environment `agy` starts from, as for
Codex. The hooks run `bash`, and on Windows the first `bash` on `PATH` must be Git Bash, not WSL's
`C:\Windows\System32\bash.exe` (otherwise the hooks see WSL's home and find no wiki). Antigravity
has no session-end event, so the per-turn Stop commit is the only capture.

## 4. Hand over

Tell them to restart the harness, then say "set up my wiki" in a new session: the `wiki-setup` skill
scaffolds the wiki and wires its `AGENTS.md` contract into their instructions. Updates:
`/plugin marketplace update compendium` in Claude Code, `codex plugin marketplace upgrade
compendium` in Codex; a pinned tag stays put until they re-add the marketplace at a newer one.
