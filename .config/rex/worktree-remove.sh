#!/usr/bin/env bash
# Remove a git worktree: show what would be lost, then close what's open in
# it, remove it, and delete its branch once merged. Run by the worktree_remove
# action (worktree.lua) in a floating pane over the window it was run from:
# worktree-remove.sh <worktree> <source-block> <closing>
#
# <closing> is JSON from the action: { sessions = [{ id, label }], panes =
# [{ session_id, session, block_id, label, program }] }, the sessions with
# every pane in the worktree and the panes in it in other sessions. They are
# closed before the folder is removed, so nothing writes into it meanwhile.
# This pane's own session goes last, since closing it ends this script.
#
# The branch is deleted only when origin/main contains it or its pull request
# is merged (squash and rebase merges leave its commits off main), so commits
# that aren't pushed stay reachable. Uncommitted and untracked files are lost
# with the folder, so removing a worktree that has any needs "discard" typed.

set -uo pipefail

usage="usage: worktree-remove.sh <worktree> <source-block> <closing>"
dir="${1:?$usage}"
source_block="${2:-}"
closing="${3:-}"
[[ -n "$closing" ]] || closing='{}'

# Hand focus back to the source pane before this one closes, or Rex moves it to
# a neighbour of the closing pane instead. Nothing to do once the session ends.
if [[ -n "$source_block" ]]; then
  trap 'rex focus "$source_block" >/dev/null 2>&1 || true' EXIT
fi

red() { printf '\033[31m%s\033[0m\n' "$*"; }

# Focus this pane once it needs input, not while Rex is dismissing the picker.
focus_confirmation() {
  if [[ -n "${REX_BLOCK:-}" ]]; then
    rex focus "$REX_BLOCK" >/dev/null 2>&1 || true
  fi
}

# Show the error until a key is pressed, then close this pane.
fail() {
  echo
  red "$*"
  focus_confirmation
  read -rsn1 -p "Press any key to close."
  exit 1
}

# Physical paths, so a symlinked parent directory doesn't break comparisons
top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || fail "Not in a git repository: $dir"
wt="$(cd "$top" && pwd -P)"
common="$(cd "$wt" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
[[ "$common" == */.git ]] || fail "Unsupported repository layout: $common"
main="${common%/.git}"
[[ "$wt" != "$main" ]] || fail "${main/#$HOME/~} is the main checkout, not a worktree."
cd "$main" || fail "Couldn't enter $main"

branch="$(git -C "$wt" symbolic-ref -q --short HEAD)" # empty when detached
# This pane's session. Rex commands default to it; it's needed by ID to tell it
# apart in <closing>, where killing it early would end this script before the
# worktree is removed.
own_session_id="$(rex whoami --json | jq -r '.session_id // empty')"
[[ -n "$own_session_id" ]] || fail "Couldn't tell which Rex session this pane is in."
# Whether closing the worktree's sessions closes this one, which ends this pane
own_session=false
jq -e --arg s "$own_session_id" '[.sessions[]?.id] | index($s)' <<<"$closing" >/dev/null && own_session=true

echo "Checking ${wt/#$HOME/~}..."
git -C "$main" fetch -q origin 2>/dev/null || echo "Fetch failed; using the refs already here."
base=main
git -C "$main" show-ref --verify -q refs/remotes/origin/main && base=origin/main

dirty="$(git -C "$wt" status --porcelain)"
# Ignored files go with the folder too; links such as .env.local only lose the link
also=""
while IFS= read -r path; do
  path="${path%/}"
  [[ -n "$path" && ! -L "$wt/$path" ]] && also="$also $path"
done < <(git -C "$wt" status --porcelain --ignored | sed -n 's/^!! //p')

pushed="no branch (detached HEAD)"
merged=""
pr="none"
if [[ -n "$branch" ]]; then
  if upstream="$(git -C "$wt" rev-parse -q --abbrev-ref '@{u}' 2>/dev/null)"; then
    ahead="$(git -C "$wt" rev-list --count '@{u}..HEAD')"
    if [[ "$ahead" == 0 ]]; then
      pushed="all pushed to $upstream"
    else
      pushed="$ahead commit(s) not pushed to $upstream"
    fi
  else
    pushed="never pushed"
  fi
  if git -C "$main" merge-base --is-ancestor "$branch" "$base"; then
    merged="it's part of $base"
  fi
  if command -v gh >/dev/null; then
    pr="$(cd "$wt" && gh pr view "$branch" --json state,url -q '.state + "  " + .url' 2>/dev/null)" || pr="none"
    [[ -z "$merged" && "$pr" == MERGED* ]] && merged="its pull request is merged"
  else
    pr="unknown (gh isn't installed)"
  fi
fi

clear
echo "Remove worktree ${wt/#$HOME/~}"
echo
printf '  %-14s %s\n' "Branch:" "${branch:-none}" "Pushed:" "$pushed" "Pull request:" "$pr"
if [[ -n "$dirty" ]]; then
  printf '  %-14s ' "Uncommitted:"
  red "$(printf '%s\n' "$dirty" | wc -l | tr -d ' ') file(s) will be lost"
  printf '%s\n' "$dirty" | head -10 | sed 's/^/                   /'
else
  printf '  %-14s %s\n' "Uncommitted:" "none"
fi
[[ -n "$also" ]] && printf '  %-14s%s\n' "Also deletes:" "$also"

echo
echo "This will:"
jq -r '.sessions[]? | "  - close the session \(.label) and its tabs"' <<<"$closing"
jq -r '.panes[]? | "  - close the pane \(.label // "untitled") in \(.session), running \(.program)"' <<<"$closing"
echo "  - remove the worktree folder"
if [[ -n "$branch" && -n "$merged" ]]; then
  echo "  - delete the branch $branch, since $merged"
elif [[ -n "$branch" ]]; then
  echo "  - keep the branch $branch, which isn't merged (delete it later with: git branch -D $branch)"
fi
echo

focus_confirmation
if [[ -n "$dirty" ]]; then
  read -r -p "Type discard to lose the uncommitted files and continue: " answer
  [[ "$answer" == discard ]] || exit 0
else
  read -r -p "Continue? [y/N] " answer
  [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]] || exit 0
fi

# Close what's open in the worktree first, so nothing writes into the folder
# while it is removed: panes in other sessions, then the worktree's other
# sessions, then this session's other tabs and the panes under this floating
# one. This session itself closes at the end.
while IFS=$'\t' read -r session block; do
  [[ -n "$block" ]] && rex block close -s "$session" "$block" >/dev/null
done < <(jq -r '.panes[]? | [.session_id, .block_id] | @tsv' <<<"$closing")
for s in $(jq -r --arg s "$own_session_id" '.sessions[]? | select(.id != $s) | .id' <<<"$closing"); do
  rex kill "$s" >/dev/null
done
if $own_session; then
  blocks="$(rex block ls --json)"
  own_window="$(jq -r --arg b "$REX_BLOCK" '.blocks[] | select(.block_id == $b) | .window_id' <<<"$blocks")"
  for w in $(rex window ls --json | jq -r --arg w "$own_window" '.windows[] | select(.window_id != $w) | .window_id'); do
    rex window close "$w" >/dev/null
  done
  others="$(jq -r --arg b "$REX_BLOCK" --arg w "$own_window" '.blocks[] | select(.window_id == $w and .block_id != $b) | .block_id' <<<"$blocks")"
  [[ -n "$others" ]] && rex block close $others >/dev/null
fi
sleep 0.5

force=()
[[ -n "$dirty" ]] && force=(--force)
git -C "$main" worktree remove ${force[@]+"${force[@]}"} "$wt" || fail "Couldn't remove the worktree."
echo "Removed ${wt/#$HOME/~}"

if [[ -n "$branch" && -n "$merged" ]]; then
  # -D, because a squash-merged branch isn't an ancestor of main; it was
  # checked above
  git -C "$main" branch -D "$branch" >/dev/null && echo "Deleted the branch $branch"
fi

echo
if $own_session; then
  echo "Closing this session..."
  sleep 2
  rex kill "$own_session_id" >/dev/null
else
  read -rsn1 -p "Done. Press any key to close."
fi
