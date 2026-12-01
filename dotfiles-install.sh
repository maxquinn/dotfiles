#!/usr/bin/env bash
# Install these dotfiles into $HOME, tracked by a bare repo in ~/.cfg (see
# README.md). Files the checkout would overwrite are moved to ~/.config-backup.
# Then installs the Brewfile's packages, if Homebrew is installed.
set -euo pipefail

repo="${DOTFILES_REPO:-https://github.com/maxquinn/dotfiles.git}"
cd "$HOME"

config() { /usr/bin/git --git-dir="$HOME/.cfg/" --work-tree="$HOME" "$@"; }

git clone --bare "$repo" "$HOME/.cfg"

if ! config checkout 2>/dev/null; then
  echo "Backing up existing files to ~/.config-backup"
  # git lists each file in the way, indented with a tab
  { config checkout 2>&1 || true; } | awk -F'\t' '/^\t/ { print $2 }' |
    while IFS= read -r file; do
      mkdir -p ".config-backup/$(dirname "$file")"
      mv "$file" ".config-backup/$file"
    done
  config checkout
fi

config config status.showUntrackedFiles no
# Cloned over HTTPS, which needs no key; push over SSH
config remote set-url origin git@github.com:maxquinn/dotfiles.git
echo "Checked out dotfiles."

if command -v brew >/dev/null; then
  echo "Installing Homebrew packages from ~/Brewfile..."
  brew bundle --file "$HOME/Brewfile" || echo "Some Homebrew packages failed; rerun: brew bundle --file ~/Brewfile"
else
  echo "Homebrew isn't installed. Install it from https://brew.sh, then run: brew bundle --file ~/Brewfile"
fi

echo "Done. Open a new shell to load the dotfiles."
