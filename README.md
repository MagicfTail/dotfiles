# Dotfiles

The same developer setup on Windows and Linux (Ubuntu/Debian, including WSL).
[chezmoi](https://chezmoi.io) manages the files and [mise](https://mise.jdx.dev) installs the tools.

## Set up a new machine

You'll be asked for the machine type (`home` or `work`) and your git name and email. The answers stay on that machine.

**Windows** (PowerShell):

```powershell
winget install -e --id Git.Git
winget install -e --id twpayne.chezmoi
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
# Open a new terminal, then:
chezmoi init --apply MagicfTail
```

**Linux**:

```sh
sudo apt-get update && sudo apt-get install -y curl git
sh -c "$(curl -fsLS get.chezmoi.io/lb)" -- init --apply MagicfTail
```

Then follow the steps printed at the end. If the `home` or `work` branch has changes you want straight away, add `--branch home` or `--branch work` after `init`.

## Where things go

| What | Where |
|---|---|
| Command-line tools and languages, everywhere | `dot_config/mise/config.toml`, or run `mise use -g <tool>` |
| Tools for home machines only | `dot_config/mise/conf.d/home.toml` |
| Windows apps and system packages (winget, apt) | `.chezmoidata/packages.yaml` |
| OpenCode settings, MCP servers and plugins | `dot_config/opencode/opencode.json` |
| Agent skills | `skills` in `.chezmoidata/packages.yaml` |
| Which files go on which machine | `.chezmoiignore` |
| Install scripts | `.chezmoiscripts/` |

Avoid `.tmpl` files where you can: the daily sync can't copy edits back into a template.

## OpenCode at work

Work models and internal servers never go in this repo. Put them in `C:\ProgramData\opencode\opencode.json` (`/etc/opencode/opencode.json` on Linux), which OpenCode loads on top of the shared config:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "experimental": { "bifrost": true },
  "providers": {
    "bifrost": { "settings": { "baseURL": "https://<bifrost address>/v1" } }
  }
}
```

Then add your key in OpenCode with `/connect`. Bifrost lists the models itself. Support for it is experimental, so if it stops working, see [custom providers](https://opencode.ai/docs/providers/#custom).

Settings changed in the app are saved to the shared config. On work machines, the daily sync asks you to review those changes instead of publishing them.

## Branches

- `home` and `work`: what each kind of machine runs. A machine only ever follows its own branch.
- `main`: changes you've decided to keep. Nothing gets from here to a machine until you ask for it.

A change travels like this:

1. You change something at home. The daily sync commits it to `home`, and your other home machines get it from there.
2. The sync opens a pull request from `home` into `main`, or updates the open one.
3. If you like the change, merge the pull request.
4. When you want it at work, run this on a work machine:

   ```sh
   pwsh ~/.local/bin/dotfiles-sync.ps1 -FromMain
   chezmoi apply
   ```

It works the same way from work to home.

Use branches for differences you're **trying out**. For **permanent** ones, use the machine type, for example `{{ if eq .machine "work" }}` in `.chezmoiignore`. Then `home` and `work` can both stay close to `main`.

### Merging a pull request

- **Everything:** use a **merge commit**. Squashing makes later merges more likely to conflict.
- **Only some of it:** run `chezmoi cd`, then:

  ```sh
  git switch main && git pull
  git cherry-pick <commit>
  git push
  git switch home   # or work
  ```

- **If it conflicts with `main`:** run the sync with `-FromMain`. If that can't merge it either, it tells you what to do.

## Daily sync

`dotfiles-sync.ps1` runs every day at 12:00, or later if the machine was off. It:

1. switches from `main` to this machine's branch if needed
2. copies your edits to managed files back into the repo, and commits each file separately
3. merges in changes from other machines on the same branch
4. scans for secrets, pushes, and opens a pull request into `main` if there isn't one

It never changes your live config. If something needs you, the next shell you open says so. The log is in `~/.local/state/dotfiles-sync/`.

Brand-new files aren't picked up until you run `chezmoi add <file>`.

To run it now: `pwsh ~/.local/bin/dotfiles-sync.ps1`
