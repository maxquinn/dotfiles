#!/usr/bin/env bash
# Open a pinned PR review. Run in Rex's Hunk tab so fetch/checkout progress
# (and any errors) are visible. Never update or reset an existing checkout.
set -uo pipefail

usage='usage: worktree-pr.sh <main> <worktree> <remote> <number> <base-oid> <head-oid> <create|existing> <shell|no-shell>'
main="${1:?$usage}"
wt="${2:?$usage}"
remote="${3:?$usage}"
number="${4:?$usage}"
base="${5:?$usage}"
head="${6:?$usage}"
mode="${7:?$usage}"
shell_tab="${8:?$usage}"

fail() {
  printf '\nOpen PR in Worktree: %s\n' "$*" >&2
  read -rsn1 -p 'Press any key to close.'
  exit 1
}

repo_git() { git -C "$main" -c core.hooksPath=/dev/null "$@"; }
has_commit() { repo_git cat-file -e "$1^{commit}" 2>/dev/null; }
checkout_matches() {
  [[ -f "$wt/.git" && ! -L "$wt" && "$wt" != "$main" ]] &&
    [[ "$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" == "$main/.git" ]] &&
    [[ "$(git -C "$wt" rev-parse --verify HEAD 2>/dev/null)" == "$head" ]]
}

# A palette-spawned terminal can also inherit the server's minimal PATH.
export PATH="${PATH:-/usr/bin:/bin}:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
command -v hunk >/dev/null || fail 'Hunk is not installed or is not on PATH.'
printf 'Opening PR #%s at %.12s against %.12s…\n' "$number" "$head" "$base"

# GitHub exposes PR heads through the base repository, including fork PRs.
# Fetch only missing objects, without changing branches, tags or FETCH_HEAD.
set --
has_commit "$head" || set -- "refs/pull/$number/head"
has_commit "$base" || set -- "$@" "$base"
if (( $# > 0 )); then
  repo_git fetch --no-tags --no-recurse-submodules --no-write-fetch-head --refmap= -- "$remote" "$@" ||
    fail 'Could not fetch the PR from the configured Git remote.'
fi
has_commit "$head" || fail 'The PR head changed while opening it. Run the action again.'
has_commit "$base" || fail 'Could not find the PR base commit.'
repo_git merge-base "$base" "$head" >/dev/null || fail 'Cannot find the PR merge base (is this a shallow clone?).'

if [[ "$mode" == create && ! -e "$wt" && ! -L "$wt" ]]; then
  GIT_LFS_SKIP_SMUDGE=1 repo_git worktree add --detach -- "$wt" "$head" || fail 'Could not create the review worktree.'
fi
checkout_matches || fail "Checkout is missing or no longer at the PR head; did not change it: $wt"

# Keep Hunk's native git navigation and the pr/<number> title convention
# used by hunk-pr-review-to-github. Pin the ref so other reviews can't move it.
ref="refs/rex/pr/$number/$head"
if [[ "$(repo_git rev-parse --verify --quiet "$ref")" != "$head" ]]; then
  repo_git update-ref --no-deref "$ref" "$head" '' || fail 'Could not pin the PR head for Hunk.'
fi
if [[ "$shell_tab" == shell ]]; then
  rex window new Shell -c "$wt" --focus=false >/dev/null || printf 'Could not open the shell tab.\n' >&2
fi
cd -- "$wt" || fail 'Could not enter the worktree.'
exec hunk diff "$base...$ref"
