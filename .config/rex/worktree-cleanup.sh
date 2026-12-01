#!/usr/bin/env bash
# Review the cleanup report in a Rex floating pane rooted at the main
# checkout. Only remove explicitly selected entries; use the same report to
# recheck each one. The CLI action itself is read-only in preview mode.
set -uo pipefail

main="$(pwd -P)"
source_block="${1:-}"
if [[ -n "$source_block" ]]; then
  trap 'rex focus "$source_block" >/dev/null 2>&1 || true' EXIT
fi

finish() {
  printf '\n%s\n' "$1"
  read -rsn1 -p "Press any key to close."
  exit "${2:-0}"
}

scan() {
  rex do worktree_cleanup --json --timeout 35s "dir=$main" preview=true "$@"
}

command -v jq >/dev/null || finish "Cleanup Worktrees requires jq." 1
printf 'Checking worktrees of %s…\n\n' "${main/#$HOME/~}"
report="$(scan)" || finish "Couldn't check worktrees. Nothing removed." 1
jq -r '
  "Comparing against " + ((.base // "no known main branch") | sub("^refs/(remotes|heads)/"; "")) + " (local refs; no fetch)\n",
  "Kept:",
  (.kept[] | "  \(.path | @json) — \(.reason | @json)"),
  "\nCandidates (closed in Rex, merged, and clean):",
  (.candidates | to_entries[] | .value as $w |
    "  \(.key + 1). \($w.path | @json) [\($w.branch)]" +
    (if ($w.ignored | length) > 0 then " — also removes \($w.ignored | join(", "))" else "" end))
' <<<"$report" || finish "Couldn't display the cleanup report. Nothing removed." 1
count="$(jq -er '.candidates | length' <<<"$report")" || finish "Couldn't read candidates. Nothing removed." 1
(( count > 0 )) || finish "No eligible worktrees."

printf '\n'
read -r -a choices -p 'Enter candidate numbers separated by spaces (blank cancels): ' || exit 0
[[ -n "${choices[0]:-}" ]] || exit 0
selected=()
for n in "${choices[@]}"; do
  if [[ ! "$n" =~ ^[1-9][0-9]*$ || ${#n} -gt ${#count} ]] || (( n > count )); then
    finish "Invalid candidate number. Nothing removed." 1
  fi
  selected[$((n - 1))]=1
done
read -r -p "Remove the ${#selected[@]} selected worktree(s)? Branches and sessions will stay. [y/N] " answer || exit 0
[[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]] || exit 0

result=0
for i in "${!selected[@]}"; do
  candidate="$(jq -ce --argjson i "$i" '.candidates[$i]' <<<"$report")" || finish "Couldn't read selection." 1
  IFS= read -r -d '' wt < <(jq -j '.path, "\u0000"' <<<"$candidate") || finish "Couldn't read worktree path." 1
  # Recheck live Rex sessions and local state, and ensure the branch, tip, and
  # ignored files are still the ones the user saw. Git makes its own final
  # check for dirty/untracked files. Never force it, prune, or delete a ref.
  if ! current="$(scan "target=$wt")"; then
    printf 'Skipped %q: could not recheck.\n' "$wt"
  elif ! jq -e --argjson selected "$candidate" '.candidates[0]? == $selected' <<<"$current" >/dev/null; then
    reason="$(jq -r 'first(.kept[] | .reason) // "worktree changed since review"' <<<"$current")"
    printf 'Skipped %q: %q.\n' "$wt" "$reason"
  elif git -C "$main" worktree remove -- "$wt"; then
    printf 'Removed %q.\n' "$wt"
    continue
  else
    printf 'Git did not remove %q.\n' "$wt"
  fi
  result=1
done

finish "Cleanup finished. No branches or sessions were removed." "$result"
