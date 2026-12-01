# Dotfiles

This is my personal dotfiles repository inspired by various places around the web.

The repo setup is inspired by this [Atlassian blog post](https://www.atlassian.com/git/tutorials/dotfiles): a bare repo in `~/.cfg` with `$HOME` as its work tree, used through the `config` alias in `.zshrc` (`config status`, `config add`, …).

## Installation

Install [Homebrew](https://brew.sh) first, then run:

```bash
curl -fsSL https://raw.githubusercontent.com/maxquinn/dotfiles/main/dotfiles-install.sh | /bin/bash
```

The script clones the repo into `~/.cfg` and checks the dotfiles out into `$HOME`. Any existing files in the way are moved to `~/.config-backup`. It then installs the packages in the `Brewfile` with `brew bundle`.

## Not in the Brewfile

Install these separately:

- [Rex](https://www.superlogical.com/rex), the terminal. Its config is in `~/.config/rex`.
- [Claude Code](https://claude.com/claude-code) and Pi, which install into `~/.local/bin`.
- [bun](https://bun.sh), which installs into `~/.bun`.
- Node.js through `fnm` (from the Brewfile), for example `fnm install --lts`.
- The [Google Cloud SDK](https://cloud.google.com/sdk/docs/install), which `.zshrc` loads from `~/Downloads/google-cloud-sdk`.
- The [.NET SDK](https://dotnet.microsoft.com/download), which `.zshrc` expects in `/usr/local/share/dotnet/x64`.
