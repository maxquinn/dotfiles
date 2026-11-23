-- Open Diff: review the source pane's repository against main in hunk.
-- The diff starts at the merge base with main, so it shows the branch's own
-- commits plus uncommitted work, as a pull request would.

local pane_directory = require("pane").directory

-- Returns the tab title for a diff of dir, such as "my-branch->main". A
-- detached HEAD shows its short commit, and a directory outside a repository
-- shows just "diff". The base is spelled main even when the diff compares
-- against origin/main.
local function diff_title(dir)
	-- Runs git in dir and returns its first line of output, or "" on failure.
	local function git(...)
		local result = rex.exec({ "git", "-C", dir, ... })
		if not (result and result.ok) then
			return ""
		end
		return (result.stdout:match("[^\n]*"))
	end
	local branch = git("rev-parse", "--abbrev-ref", "HEAD")
	if branch == "HEAD" then
		branch = git("rev-parse", "--short", "HEAD")
	end
	if branch == "" then
		return "diff"
	end
	return branch .. "->main"
end

-- The hunk command for dir. It compares against origin/main, which a local
-- main often lags, and uses main when there is no origin/main. It falls back
-- to the ref itself when the merge base cannot be found.
local function hunk_block(dir)
	return {
		block = {
			flavor = "com.superlogical.terminal.shell",
			options = {
				cwd = dir,
				command = {
					"sh",
					"-c",
					[[
        ref=main
        git rev-parse --verify -q origin/main >/dev/null && ref=origin/main
        base=$(git merge-base "$ref" HEAD 2>/dev/null) || base=$ref
        exec hunk diff "$base"]],
				},
			},
		},
	}
end

rex.action({
	name = "open_diff_pane",
	title = "Open Diff in Pane",
	run = function(ctx)
		local dir, err = pane_directory(ctx)
		if not dir then
			error("Open Diff: " .. tostring(err))
		end
		return rex.call("session.new_split", {
			session_id = ctx.session_id,
			anchor_block_id = ctx.block_id,
			direction = "horizontal",
			side = "after",
			focus = true,
			layout = hunk_block(dir),
		})
	end,
})

rex.action({
	name = "open_diff_tab",
	title = "Open Diff in Tab",
	run = function(ctx)
		local dir, err = pane_directory(ctx)
		if not dir then
			error("Open Diff: " .. tostring(err))
		end
		return rex.call("session.new_window", {
			session_id = ctx.session_id,
			window_label = diff_title(dir),
			focus = true,
			layout = hunk_block(dir),
		})
	end,
})
