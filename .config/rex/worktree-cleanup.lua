-- Read-only cleanup policy. worktree-cleanup.sh uses this report both for
-- review and to check each selected checkout again just before removal.
local M = {}

local function git(dir, ...)
  return rex.exec({ "git", "--no-optional-locks", "-C", dir, ... }, { timeout = 8 })
end

local function inside(path, dir)
  return path == dir or path:sub(1, #dir + 1) == dir .. "/"
end

local function basename(path)
  return path:match("[^/]+$")
end

local function worktrees(main)
  local r, err = git(main, "worktree", "list", "--porcelain", "-z")
  if not (r and r.ok) then
    return nil, "couldn't list worktrees: " .. tostring(r and r.stderr or err)
  end
  local list, current = {}, nil
  for field in r.stdout:gmatch("([^%z]+)%z") do
    local key, value = field:match("^(%S+) ?(.*)$")
    if key == "worktree" then
      current = { path = value }
      table.insert(list, current)
    elseif current and key == "branch" then
      current.branch = value:match("^refs/heads/(.+)$")
    elseif current and key == "HEAD" then
      current.head = value
    elseif current and (key == "locked" or key == "prunable") then
      current[key] = true
    end
  end
  table.remove(list, 1) -- Git lists the main checkout first.
  return list
end

local function open_in_rex(path, panes, sessions)
  for _, p in ipairs(panes) do
    if inside(p.cwd, path) then return true end
    -- E.g. a dev server's cwd moved but its parent shell is still here.
    for _, ancestor in ipairs(p.ancestors or {}) do
      if ancestor.cwd and inside(ancestor.cwd, path) then return true end
    end
  end
  -- A new worktree session is named for the folder before its shell cd's.
  for _, s in ipairs(sessions) do
    if s.label == basename(path) then return true end
  end
  return false
end

-- Git remove deletes ignored files too, without --force. Only allow common
-- regenerable artifacts at the root and the exact shared link the worktree
-- setup creates. In particular, keep local .env files, logs, and ignored scripts.
local disposable = { ["node_modules/"] = true, [".next/"] = true, ["tsconfig.tsbuildinfo"] = true }
local function disposable_ignored(main, path, entry)
  if disposable[entry] then return true end
  if entry ~= ".env.local" then return false end
  local link = rex.exec({ "readlink", path .. "/" .. entry }, { timeout = 2 })
  if not (link and link.ok) then return false end
  local dest = link.stdout:gsub("\n$", "")
  if dest == main .. "/.env.local" then return true end
  return path:match("^(.*)/[^/]+$") == main:match("^(.*)/[^/]+$")
    and dest == "../" .. basename(main) .. "/.env.local"
end

local operation_markers = {
  "BISECT_START", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "sequencer",
}

-- A reason to keep the checkout, or nil and the ignored entries it can lose.
local function inspect(main, w, base, panes, sessions)
  if w.locked then return "Locked" end
  if w.prunable then return "Missing or marked prunable by Git" end
  if open_in_rex(w.path, panes, sessions) then return "Open in Rex" end
  if not w.branch or not w.head then return "Detached HEAD or missing branch" end
  if not base then return "No origin/main or local main to check against" end

  local ancestor = git(main, "merge-base", "--is-ancestor", w.head, base)
  if ancestor and ancestor.code == 1 then return "Not an ancestor of " .. base end
  if not (ancestor and ancestor.ok) then return "Could not check merge status" end

  local gitdir = git(w.path, "rev-parse", "--absolute-git-dir")
  gitdir = gitdir and gitdir.ok and gitdir.stdout:gsub("\n$", "")
  if not gitdir or not inside(gitdir, main .. "/.git/worktrees") then
    return "Could not verify the linked checkout"
  end
  for _, marker in ipairs(operation_markers) do
    local f = io.open(gitdir .. "/" .. marker, "r")
    if f then
      f:close()
      return "Git operation in progress"
    end
  end

  local status = git(w.path, "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false",
    "status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignored=matching", "--ignore-submodules=none")
  if not (status and status.ok) then return "Could not check local files" end
  local ignored = {}
  for entry in status.stdout:gmatch("([^%z]+)%z") do
    if entry:sub(1, 3) ~= "!! " then return "Uncommitted changes or untracked files" end
    table.insert(ignored, entry:sub(4))
  end
  -- Status can omit changes to assume-unchanged or skip-worktree files.
  local index = git(w.path, "ls-files", "-v", "-z")
  if not (index and index.ok) then return "Could not check the index" end
  for entry in index.stdout:gmatch("([^%z]+)%z") do
    if entry:match("^[a-zS] ") then return "Index hides some files from status" end
  end
  for _, entry in ipairs(ignored) do
    if not disposable_ignored(main, w.path, entry) then return "Ignored local files (e.g. " .. entry .. ")" end
  end
  return nil, ignored
end

function M.report(main, panes, sessions, target)
  local list, err = worktrees(main)
  if not list then return nil, err end
  local base
  for _, ref in ipairs({ "refs/remotes/origin/main", "refs/heads/main" }) do
    local probe = git(main, "show-ref", "--verify", "--quiet", ref)
    if probe and probe.ok then
      base = ref
      break
    end
  end
  local report = { repository = main, base = base, candidates = {}, kept = {} }
  for _, w in ipairs(list) do
    if not target or target == w.path then
      local reason, ignored = inspect(main, w, base, panes, sessions)
      if reason then
        w.reason = reason
        table.insert(report.kept, w)
      else
        w.ignored = ignored
        table.insert(report.candidates, w)
      end
    end
  end
  return report
end

return M
