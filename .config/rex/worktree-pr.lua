-- Resolve a PR against the current clone, not GitHub CLI's selected repo
-- (which can be an upstream fork parent). Only fetch through a configured remote.
local M = {}

local function remote_repo(url)
  local path = url and (
    url:match("^https://github%.com/(.+)$")
    or url:match("^https://[^/@]+@github%.com/(.+)$")
    or url:match("^git@github%.com:(.+)$")
    or url:match("^ssh://git@github%.com/(.+)$")
  )
  path = path and path:gsub("/$", ""):gsub("%.git$", "")
  return path and path:match("^([%w-]+/[%w._-]+)$")
end

local function oid(value)
  return type(value) == "string" and #value == 40 and value:match("^[a-f0-9]+$")
end

function M.resolve(main, selector, git)
  selector = selector:match("^%s*(.-)%s*$")
  local number = selector:match("^#?([1-9]%d*)$")
  local repo
  if not number then
    local path, n, suffix = selector:match("^https://github%.com/([%w-]+/[%w._-]+)/pull/([1-9]%d*)(.*)$")
    if not path or (suffix ~= "" and not suffix:match("^[/#?]")) then
      return nil, "Enter a pull request number or a github.com pull request URL."
    end
    repo, number = path:lower(), n
  end

  local remote, remote_path
  local function matches(name)
    local path = remote_repo(git(main, "remote", "get-url", name))
    if path and (not repo or path:lower() == repo) then
      remote, remote_path = name, path
      return true
    end
  end
  if not matches("origin") and repo then
    for name in (git(main, "remote") or ""):gmatch("[^\n]+") do
      if name ~= "origin" and matches(name) then break end
    end
  end
  if not remote then
    return nil, repo and ("No Git remote for github.com/" .. repo .. " in this checkout.")
      or "PR numbers need a GitHub origin remote; use a PR URL for another configured remote."
  end

  -- Palette actions run on the Rex server, which may have only the system
  -- PATH. Use env to resolve gh with the fallback directories, not rex.exec.
  local path = os.getenv("PATH")
  path = (path and path ~= "" and path or "/usr/bin:/bin")
    .. ":/opt/homebrew/bin:/usr/local/bin:" .. os.getenv("HOME") .. "/.local/bin"
  local result, err = rex.exec({
    "/usr/bin/env", "PATH=" .. path, "GH_PROMPT_DISABLED=1",
    "gh", "pr", "view", "--repo", "github.com/" .. remote_path, number, "--json",
    "number,headRefOid,baseRefOid,headRefName,isCrossRepository",
  }, { cwd = main, timeout = 15 })
  if result and result.code == 127 then
    return nil, "GitHub CLI (gh) wasn't found. Install it (e.g. brew install gh), then run gh auth login."
  end
  if not (result and result.ok) then
    local reason = result and result.stderr:gsub("%s+$", "") or tostring(err)
    return nil, reason ~= "" and reason or "Could not read the PR from GitHub (check gh auth and try again)."
  end
  local pr = rex.json.decode(result.stdout)
  if type(pr) ~= "table" or tostring(pr.number) ~= number or not (oid(pr.headRefOid) and oid(pr.baseRefOid)) then
    return nil, "GitHub did not return the PR's base and head commits."
  end
  pr.remote = remote
  return pr
end

return M
