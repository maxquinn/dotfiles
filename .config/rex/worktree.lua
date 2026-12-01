-- Open or Create Worktree: pick a branch of the source pane's repository in
-- the command palette, or type a new one. Reuse an open session or open a
-- session with a tab that runs bun install and a lazygit tab.
--
-- The picker lists local branches, then origin's that have no local branch,
-- newest first. A branch that already has a worktree opens that one, wherever
-- it is, and one whose session is already open switches to it. Otherwise the
-- worktree goes beside the main checkout, named <prefix>-<branch> (see
-- prefixes), and a new branch starts from origin/main (see worktree-new.sh).
-- A name typed that only exists on origin since the last fetch is found
-- once worktree-new.sh fetches.
--
-- The session is only created once the branch is chosen and checked. A
-- floating pane over its first tab runs worktree-new.sh, which shows the git
-- output and closes to reveal the workspace.
--
-- From the CLI: rex do worktree_new branch=feat/foo [dir=PATH]. That doesn't
-- switch the app to the session; use alt+o.

local pane = require("pane")
local config_dir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/rex"
local home = os.getenv("HOME")

-- Where the floating panes sit, as [x, y, w, h] fractions of the window.
local bounds = { 0.15, 0.15, 0.7, 0.7 }

-- Folder name prefix for each main checkout; any other uses its own name.
local prefixes = { ["checkout-fabric"] = "fabric" }

local function git(dir, ...)
  local r = rex.exec({ "git", "-C", dir, ... }, { timeout = 10 })
  if r and r.ok then
    -- Preserve the final tab when a branch has no worktree path.
    return (r.stdout:gsub("\n$", ""))
  end
end

local function basename(path)
  return path:match("([^/]+)/*$")
end

local function tilde(path)
  if path:sub(1, #home + 1) == home .. "/" then
    return "~" .. path:sub(#home + 1)
  end
  return path
end

-- The main checkout of dir's repository, even when dir is in a worktree: the
-- common git directory is the main checkout's .git.
local function main_checkout(dir)
  local common = git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
  if not common then
    return nil, "not in a git repository: " .. dir
  end
  local main = common:match("^(.*)/%.git$")
  if not main then
    return nil, "unsupported repository layout: " .. common
  end
  return main
end

-- Every branch, as { name, date, worktree, remote }, local ones first and each
-- newest first. Origin's HEAD and branches with a local namesake are left out.
local function branches(main)
  local list, seen = {}, {}
  local out = git(main, "for-each-ref", "--sort=-committerdate",
    "--format=%(refname:short)%09%(committerdate:relative)%09%(worktreepath)", "refs/heads") or ""
  for line in out:gmatch("[^\n]+") do
    local name, date, worktree = line:match("^([^\t]*)\t([^\t]*)\t(.*)$")
    if name then
      seen[name] = true
      table.insert(list, { name = name, date = date, worktree = worktree ~= "" and worktree or nil })
    end
  end
  out = git(main, "for-each-ref", "--sort=-committerdate",
    "--format=%(refname:short)%09%(committerdate:relative)", "refs/remotes/origin") or ""
  for line in out:gmatch("[^\n]+") do
    local ref, date = line:match("^([^\t]*)\t(.*)$")
    local name = ref and ref:match("^origin/(.+)$")
    if name and name ~= "HEAD" and not seen[name] then
      table.insert(list, { name = name, date = date, remote = true })
    end
  end
  return list
end

-- Every terminal pane in every session and the session list. Cleanup uses a
-- strict scan: if we can't tell what's open, don't suggest anything to remove.
local function scan_panes(strict)
  local panes = {}
  local listing, err = rex.call("session.list")
  if strict and not (listing and listing.sessions) then
    return nil, "couldn't list sessions: " .. tostring(err)
  end
  local sessions = listing and listing.sessions or {}
  for _, s in ipairs(sessions) do
    local attached, attach_err = rex.call("session.attach", { session_id = s.session_id })
    local view, view_err = rex.session.view{ session_id = s.session_id }
    if strict and (not attached or not view) then
      return nil, "couldn't inspect session " .. s.label .. ": " .. tostring(attach_err or view_err)
    end
    for _, window in ipairs(view and view.windows or {}) do
      for _, layer in ipairs(window.layers or {}) do
        for _, b in ipairs(layer.blocks or {}) do
          if b.creator_name == "com.superlogical.terminal" then
            local proc, proc_err = rex.block.call("com.superlogical.terminal", "process", { session_id = s.session_id, block_id = b.block_id })
            local fg = proc and proc.foreground
            if fg and fg.cwd then
              table.insert(panes, {
                session_id = s.session_id,
                session_label = s.label,
                window_label = window.label,
                block_id = b.block_id,
                label = b.label,
                cwd = fg.cwd,
                ancestors = proc.ancestors,
                program = ((fg.argv0 or fg.name or ""):match("[^/]+$") or ""):gsub("^%-", ""),
              })
            elseif strict and not (proc and not fg and proc.last_exit) then
              return nil, "couldn't determine a pane's directory in " .. s.label .. (proc_err and ": " .. proc_err or "")
            end
          end
        end
      end
    end
  end
  return panes, sessions
end

local function inside(path, dir)
  return path == dir or path:sub(1, #dir + 1) == dir .. "/"
end

-- What's open in a worktree: sessions with every pane inside it, which are
-- the worktree's own, and the panes inside it in sessions that also have
-- panes elsewhere.
local function open_in(panes, wt)
  local by_session, order = {}, {}
  for _, p in ipairs(panes) do
    local s = by_session[p.session_id]
    if not s then
      s = { id = p.session_id, label = p.session_label, all_inside = true, inside = {} }
      by_session[p.session_id] = s
      table.insert(order, s)
    end
    if inside(p.cwd, wt) then
      table.insert(s.inside, p)
    else
      s.all_inside = false
    end
  end
  local sessions, mixed_panes = {}, {}
  for _, s in ipairs(order) do
    if #s.inside > 0 and s.all_inside then
      table.insert(sessions, { id = s.id, label = s.label })
    elseif #s.inside > 0 then
      for _, p in ipairs(s.inside) do
        table.insert(mixed_panes, p)
      end
    end
  end
  return sessions, mixed_panes
end

-- The open session for a worktree path, as { id, label }: the one named
-- after its folder, as the action names them, or else the first with a pane
-- in it. Sessions you named after the work are found by their panes, so a
-- worktree that's already open isn't opened a second time.
local function open_sessions()
  local panes = scan_panes()
  local by_label = {}
  for _, p in ipairs(panes) do
    by_label[p.session_label] = by_label[p.session_label] or { id = p.session_id, label = p.session_label }
  end
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    by_label[s.label] = by_label[s.label] or { id = s.session_id, label = s.label }
  end
  return function(wt)
    local own = by_label[basename(wt)]
    if own then
      return own
    end
    for _, p in ipairs(panes) do
      if inside(p.cwd, wt) then
        return { id = p.session_id, label = p.session_label }
      end
    end
  end
end

local open_or_create_title = "Open or Create Worktree"

-- Asks for the branch. Returns its name, or nil and why there's no answer.
local function ask_branch(main, open)
  local items = {}
  for _, b in ipairs(branches(main)) do
    if b.worktree ~= main then -- the main checkout's own branch can't have another
      local subtitle
      if b.worktree then
        local session = open(b.worktree)
        local outcome = session and "Switch to session: " .. session.label or "Open existing checkout"
        subtitle = outcome .. " · " .. tilde(b.worktree)
      else
        subtitle = "Create worktree · " .. (b.remote and "origin branch" or "local branch")
      end
      table.insert(items, {
        id = b.name,
        subtitle = subtitle,
        detail = b.date,
        icon = b.worktree and "folder" or "branch",
      })
    end
  end
  local title = open_or_create_title .. " · " .. basename(main)
  local placeholder = "Filter branches, or type a new branch name"
  while true do
    local answer, why = rex.ui.pick{
      title = title,
      placeholder = placeholder,
      items = items,
      allow_other = true,
    }
    if answer == nil then
      return nil, why
    end
    local branch = type(answer) == "table" and answer.text or answer
    branch = branch:match("^%s*(.-)%s*$")
    if branch ~= "" and git(main, "check-ref-format", "--branch", branch) then
      return branch
    end
    title = "Not a valid branch name: " .. branch
    placeholder = "Type another branch name"
  end
end

rex.action{
  name = "worktree_new",
  title = open_or_create_title,
  description = "Pick or name a branch: switch to its session, open its existing checkout, or create a worktree.",
  category = "Session",
  keywords = "git new worktree branch lazygit",
  args = { branch = "string?", dir = "string?" },
  run = function(ctx, args)
    local dir = args.dir
    if not dir then
      local err
      dir, err = pane.directory(ctx)
      if not dir then
        error(open_or_create_title .. ": " .. tostring(err), 0)
      end
    end
    local main, err = main_checkout(dir)
    if not main then
      error(open_or_create_title .. ": " .. err, 0)
    end
    local open = open_sessions()

    local branch = args.branch
    if not branch then
      local why
      branch, why = ask_branch(main, open)
      if not branch then
        if why == "cancelled" then
          return { cancelled = true }
        end
        error(open_or_create_title .. ": couldn't ask for a branch (" .. tostring(why) .. "); pass branch=NAME", 0)
      end
    elseif not git(main, "check-ref-format", "--branch", branch) then
      error(open_or_create_title .. ": not a valid branch name: " .. branch, 0)
    end
    if git(main, "rev-parse", "--abbrev-ref", "HEAD") == branch then
      error(open_or_create_title .. ": " .. branch .. " is checked out in the main checkout " .. tilde(main), 0)
    end

    -- The branch's own worktree if it has one, else a new one beside main
    local wt
    for _, b in ipairs(branches(main)) do
      if b.name == branch and b.worktree then
        wt = b.worktree
      end
    end
    if not wt then
      local prefix = prefixes[basename(main)] or basename(main)
      wt = main:match("^(.*)/[^/]+$") .. "/" .. prefix .. "-" .. branch:gsub("[^%w%._%-]", "-")
    end
    local name = basename(wt)

    -- Only the app's own key and palette requests can switch it without
    -- Remote Control
    local can_switch = ctx.origin == "key" or ctx.origin == "palette"

    -- Switch to the worktree's session if it's open, rather than opening a
    -- second one
    local session = open(wt)
    if session then
      if can_switch then
        rex.client.queue("session.select", { session_id = session.id })
      end
      return { session_id = session.id, label = session.label, existing = true, switched = can_switch }
    end

    -- A plain shell that worktree-new.sh moves into the worktree
    local created
    created, err = rex.call("session.create", {
      label = name,
      initial_windows = {
        {
          layout = rex.layout.block{
            flavor = "com.superlogical.terminal.shell",
            options = { cwd = dir },
          },
        },
      },
    })
    if not created then
      error(open_or_create_title .. ": " .. tostring(err), 0)
    end
    local window = created.initial_windows[1]

    -- The action can only change a session it's attached to, and rex.session
    -- only reaches the one it was run from
    local float
    float, err = rex.call("session.attach", { session_id = created.session_id })
    if float then
      float, err = rex.call("session.new_layer", {
        session_id = created.session_id,
        window_id = window.window_id,
        bounds = bounds,
        focus = true,
        layout = rex.layout.block{
          flavor = "com.superlogical.terminal.shell",
          options = { cwd = main, command = { config_dir .. "/worktree-new.sh", main, window.block_ids[1], branch, wt } },
        },
      })
    end
    if not float then
      rex.call("session.destroy", { session_id = created.session_id })
      error(open_or_create_title .. ": " .. tostring(err), 0)
    end

    if can_switch then
      rex.client.queue("session.select", { session_id = created.session_id })
    end
    return { session_id = created.session_id, worktree = wt, switched = can_switch }
  end,
}

-- Open a GitHub PR in an exact, pinned checkout. The first tab prepares the
-- worktree and becomes the Hunk review; slow fetches run in the tab instead
-- of holding up the action. From the CLI: rex do worktree_pr pr=123 dir=PATH.
rex.action{
  name = "worktree_pr",
  title = "Open PR in Worktree",
  description = "Open a GitHub pull request by URL or number and review its exact diff in Hunk.",
  category = "Session",
  keywords = "git github pull request worktree hunk review",
  args = { pr = "string?", dir = "string?" },
  run = function(ctx, args)
    local function fail(err)
      error("Open PR in Worktree: " .. tostring(err), 0)
    end
    local dir, err = args.dir, nil
    if not dir then
      dir, err = pane.directory(ctx)
      if not dir then fail(err) end
    end
    local main
    main, err = main_checkout(dir)
    if not main then fail(err) end

    local selector = args.pr
    if not selector then
      selector, err = rex.ui.input{
        title = "Open PR in Worktree · " .. basename(main),
        placeholder = "GitHub PR URL or number (e.g. #123)",
        confirm = "Open PR in Hunk",
      }
      if selector == nil then
        if err == "cancelled" then return { cancelled = true } end
        fail("couldn't ask for a PR (" .. tostring(err) .. "); pass pr=URL_OR_NUMBER")
      end
    end

    local pr
    pr, err = require("worktree-pr").resolve(main, selector, git)
    if not pr then fail(err) end
    local base, head, number = pr.baseRefOid, pr.headRefOid, tostring(pr.number)
    local prefix = prefixes[basename(main)] or basename(main)
    local name = prefix .. "-pr-" .. number .. "-" .. head:sub(1, 12)
    local wt = main:match("^(.*)/[^/]+$") .. "/" .. name
    local allow_create = true
    -- If there's no review checkout already, reuse the PR branch's own linked
    -- checkout when it's at this exact commit. A fork's branch name alone is
    -- not meaningful in this repository. Never reuse the main checkout.
    if pr.isCrossRepository == false and git(wt, "rev-parse", "--verify", "HEAD") ~= head then
      for _, b in ipairs(branches(main)) do
        if b.name == pr.headRefName and b.worktree and b.worktree ~= main
          and git(b.worktree, "rev-parse", "--verify", "HEAD") == head then
          wt, allow_create = b.worktree, false
          break
        end
      end
    end

    local window_label = "PR #" .. number .. " · Hunk · " .. head:sub(1, 12) .. " @ " .. base:sub(1, 12)
    local session_id, review_block
    for _, p in ipairs(scan_panes()) do
      if inside(p.cwd, wt) then
        session_id = session_id or p.session_id
        if p.window_label == window_label and p.program == "hunk" then
          session_id, review_block = p.session_id, p.block_id
          break
        end
      end
    end
    local can_switch = ctx.origin == "key" or ctx.origin == "palette"
    if session_id then
      local attached
      attached, err = rex.call("session.attach", { session_id = session_id })
      if not attached then fail(err) end
    end
    if review_block then
      local focused
      focused, err = rex.call("session.focus_block", { session_id = session_id, block_id = review_block })
      if not focused then fail(err) end
    else
      local layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = {
          cwd = main,
          command = { config_dir .. "/worktree-pr.sh", main, wt, pr.remote, number, base, head,
            allow_create and "create" or "existing", session_id and "no-shell" or "shell" },
        },
      }
      local opened
      if session_id then
        opened, err = rex.call("session.new_window", { session_id = session_id, window_label = window_label, layout = layout })
      else
        opened, err = rex.call("session.create", { label = name, initial_windows = { { window_label = window_label, layout = layout } } })
        session_id = opened and opened.session_id
      end
      if not opened then fail(err) end
    end
    if can_switch then rex.client.queue("session.select", { session_id = session_id }) end
    return { session_id = session_id, pr = pr.number, worktree = wt, head = head,
      reused_review = review_block ~= nil, switched = can_switch }
  end,
}

-- Remove Worktree: pick one of the repository's worktrees in the command
-- palette, with the source pane's own first, then show what removing it would
-- lose and ask to confirm, close what's open in it, remove it, and delete its
-- branch once merged. worktree-remove.sh shows the summary and does the work
-- in a floating pane over the source pane's window.
--
-- What's open in the worktree is closed first, so nothing writes into the
-- folder while it is removed: a session whose panes are all in it, and in a
-- session that also has panes elsewhere, just the panes in it. The summary
-- lists both before asking.
--
-- From the CLI: rex do worktree_remove dir=PATH removes the worktree PATH is
-- in, without the picker.

-- The repository's worktrees other than the main checkout, as { path, branch
-- }, with branch nil for a detached HEAD.
local function worktrees(main)
  local list, current = {}, nil
  for line in ((git(main, "worktree", "list", "--porcelain") or "") .. "\n"):gmatch("([^\n]*)\n") do
    local path = line:match("^worktree (.+)$")
    if path then
      current = { path = path }
      if path ~= main then
        table.insert(list, current)
      end
    elseif current and line:match("^branch refs/heads/") then
      current.branch = line:match("^branch refs/heads/(.+)$")
    end
  end
  return list
end

-- Asks which worktree to remove. Returns its path, or nil and why there's no
-- answer.
local function ask_worktree(main, here, panes)
  local base = git(main, "rev-parse", "--verify", "-q", "origin/main") and "origin/main" or "main"
  local tracking = {}
  for line in (git(main, "for-each-ref", "--format=%(refname:short)%09%(upstream:track)", "refs/heads") or ""):gmatch("[^\n]+") do
    local name, track = line:match("^([^\t]*)\t(.*)$")
    if name then
      tracking[name] = track
    end
  end

  local items = {}
  for _, w in ipairs(worktrees(main)) do
    local sessions, mixed = open_in(panes, w.path)
    local parts = { w.branch or "detached HEAD" }
    for _, s in ipairs(sessions) do
      table.insert(parts, "session " .. s.label)
    end
    if #mixed > 0 then
      table.insert(parts, #mixed .. " pane(s) in " .. mixed[1].session_label)
    end
    table.insert(parts, tilde(w.path))

    local detail = ""
    if w.branch and git(main, "merge-base", "--is-ancestor", w.branch, base) then
      detail = "no new commits"
    elseif w.branch and tracking[w.branch] == "[gone]" then
      detail = "remote gone"
    elseif w.branch and (tracking[w.branch] or ""):match("ahead") then
      detail = "unpushed"
    end

    local item = {
      id = w.path,
      title = basename(w.path) .. (here and inside(here, w.path) and " (this pane)" or ""),
      subtitle = table.concat(parts, " · "),
      detail = detail,
      icon = "folder",
    }
    if here and inside(here, w.path) then
      table.insert(items, 1, item)
    else
      table.insert(items, item)
    end
  end
  if #items == 0 then
    error("Remove Worktree: " .. basename(main) .. " has no worktrees", 0)
  end
  return rex.ui.pick{
    title = "Remove a worktree of " .. basename(main),
    placeholder = "Filter worktrees",
    confirm = "Review and remove",
    items = items,
  }
end

rex.action{
  name = "worktree_remove",
  title = "Remove Worktree",
  description = "Pick a worktree of this pane's repository, close what's open in it, remove it, and delete its branch once merged.",
  category = "Session",
  keywords = "git worktree branch delete clean up",
  args = { dir = "string?" },
  run = function(ctx, args)
    local dir, err = args.dir, nil
    if not dir then
      dir, err = pane.directory(ctx)
      if not dir then
        error("Remove Worktree: " .. tostring(err), 0)
      end
    end
    local main
    main, err = main_checkout(dir)
    if not main then
      error("Remove Worktree: " .. err, 0)
    end
    local panes = scan_panes()

    local wt
    if args.dir then
      for _, w in ipairs(worktrees(main)) do
        if inside(dir, w.path) then
          wt = w.path
        end
      end
      if not wt then
        error("Remove Worktree: " .. tilde(dir) .. " isn't in a worktree of " .. tilde(main), 0)
      end
    else
      local why
      wt, why = ask_worktree(main, dir, panes)
      if not wt then
        if why == "cancelled" then
          return { cancelled = true }
        end
        error("Remove Worktree: couldn't ask which worktree (" .. tostring(why) .. "); pass dir=PATH", 0)
      end
    end

    local sessions, mixed = open_in(panes, wt)
    local closing = { sessions = sessions, panes = {} }
    for _, p in ipairs(mixed) do
      table.insert(closing.panes, {
        session_id = p.session_id,
        session = p.session_label,
        block_id = p.block_id,
        label = p.label,
        program = p.program,
      })
    end

    local float
    float, err = rex.session.new_layer{
      session_id = ctx.session_id,
      window_id = pane.window(ctx),
      bounds = bounds,
      -- Let the script take focus when it prompts, after the picker closes.
      focus = false,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = {
          cwd = main,
          command = { config_dir .. "/worktree-remove.sh", wt, ctx.block_id or "", rex.json.encode(closing) },
        },
      },
    }
    if not float then
      error("Remove Worktree: " .. tostring(err), 0)
    end
    return { worktree = wt, closing = closing }
  end,
}

-- Cleanup Worktrees opens a review terminal. From the CLI, the same action
-- previews by default: rex do worktree_cleanup dir=PATH --json
rex.action{
  name = "worktree_cleanup",
  title = "Cleanup Worktrees",
  description = "Review and remove unused, clean worktrees already merged into main. Keeps branches and open sessions.",
  category = "Session",
  keywords = "git worktree prune clean up stale unused",
  args = { dir = "string?", preview = "boolean?", target = "string?" },
  run = function(ctx, args)
    local function fail(err)
      error("Cleanup Worktrees: " .. tostring(err), 0)
    end
    local dir, err = args.dir, nil
    if not dir then
      dir, err = pane.directory(ctx)
      if not dir then fail(err) end
    end
    local main
    main, err = main_checkout(dir)
    if not main then fail(err) end

    local preview = args.preview
    if preview == nil then
      preview = ctx.origin ~= "palette" and ctx.origin ~= "key"
    end
    if preview then
      local panes, sessions = scan_panes(true)
      if not panes then fail(sessions) end
      local report
      report, err = require("worktree-cleanup").report(main, panes, sessions, args.target)
      if not report then fail(err) end
      return report
    end

    local float
    float, err = rex.session.new_layer{
      session_id = ctx.session_id,
      window_id = pane.window(ctx),
      bounds = bounds,
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = {
          cwd = main,
          command = { config_dir .. "/worktree-cleanup.sh", ctx.block_id or "" },
        },
      },
    }
    if not float then fail(err) end
    return { repository = main, preview = false }
  end,
}
