#!/usr/bin/env bash
# Create a git worktree, or use the branch's existing one, and turn this
# session into its workspace: the first tab's shell moves into the worktree
# and runs bun install, and a second tab runs lazygit. Run by the worktree_new
# action (worktree.lua), which picks the branch, names the worktree, and
# creates this session under the worktree's folder name, in a floating pane
# over its first tab that closes once the worktree is ready:
# worktree-new.sh <main-checkout> <shell-block> <branch> <worktree-path>
#
# A branch that exists locally or on origin is checked out; a new one starts
# from origin/main, or main when there is no origin/main.

set -uo pipefail

usage="usage: worktree-new.sh <main-checkout> <shell-block> <branch> <worktree-path>"
main="${1:?$usage}"
shell="${2:?$usage}" # the first tab's shell
branch="${3:?$usage}"
wt="${4:?$usage}"

# Files a worktree shares with the main checkout, as symlinks. Not .env: it
# holds each worktree's own database override.
shared_files=(.env.local)

# Show the error until a key is pressed, then close this session.
fail() {
  printf '\n\033[31m%s\033[0m\n' "$*" >&2
  read -rsn1 -p "Press any key to close this session."
  rex kill "$(rex whoami --json | jq -r .session_id)" >/dev/null 2>&1
  exit 1
}

# Spelled as the check below spells it, so the two compare equal
common="$(cd "$main/.git" 2>/dev/null && pwd)" || fail "Not a main checkout: $main"

if [[ -d "$wt" ]]; then
  [[ "$(cd "$wt" && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd)" == "$common" ]] ||
    fail "$wt exists but isn't a worktree of $main"
  echo "Using the existing worktree ${wt/#$HOME/~}"
elif git -C "$main" show-ref --verify -q "refs/heads/$branch"; then
  git -C "$main" worktree add "$wt" "$branch" || fail "Couldn't create the worktree"
else
  echo "Fetching origin..."
  git -C "$main" fetch -q origin || echo "Fetch failed; using the refs already here."
  if git -C "$main" show-ref --verify -q "refs/remotes/origin/$branch"; then
    git -C "$main" worktree add --track -b "$branch" "$wt" "origin/$branch" || fail "Couldn't create the worktree"
  else
    base=main
    git -C "$main" show-ref --verify -q refs/remotes/origin/main && base=origin/main
    # --no-track, so a push doesn't default to the base branch
    git -C "$main" worktree add --no-track -b "$branch" "$wt" "$base" || fail "Couldn't create the worktree"
  fi
fi

# Relative links, like the existing worktrees, for one beside main
for f in "${shared_files[@]}"; do
  if [[ -e "$main/$f" && ! -e "$wt/$f" && ! -L "$wt/$f" ]]; then
    target="$main/$f"
    [[ "$(dirname "$wt")" == "$(dirname "$main")" ]] && target="../$(basename "$main")/$f"
    ln -s "$target" "$wt/$f" && echo "Linked $f"
  fi
done

# A shell with lazygit typed into it, so quitting lazygit leaves a prompt, and
# it runs through ~/.config/rex/bin/resume-shim, so Rex resumes it after a
# restart
jq -n --arg cwd "$wt" '{
  window_label: "lazygit",
  focus: false,
  layout: { block: { flavor: "com.superlogical.terminal.shell", options: { cwd: $cwd, initial_input: "lazygit\n" } } }
}' | rex api call -s "$REX_BLOCK" session.new_window - >/dev/null ||
  echo "Couldn't open the lazygit tab"

# Typed into the first tab's shell, so bun install gets the interactive PATH
# (bun, node) and the tab is left at a prompt in the worktree
printf 'cd %q && bun install\n' "$wt" | rex send -b "$shell" ||
  fail "Couldn't start bun install in $wt"
