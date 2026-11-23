-- Helpers for actions that work on the pane they were run from.

local M = {}

-- Returns the source pane's working directory as a plain path, or nil and a
-- reason. It prefers the directory the shell reports as an OSC 7 file:// URL.
-- A shell without that integration, or a program running in the pane, reports
-- nothing, so it falls back to the working directory of the pane's foreground
-- process, then of the nearest ancestor that has one.
function M.directory(ctx)
	if not ctx.block_id then
		return nil, "no source pane"
	end
	local target = { session_id = ctx.session_id, block_id = ctx.block_id }

	local status = rex.block.call("com.superlogical.terminal", "pwd", target)
	local url = status and status.pwd or ""
	local path = url:match("^file://[^/]*(/.*)$") or url
	path = path:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end)
	if path ~= "" then
		return path
	end

	local process, err = rex.block.call("com.superlogical.terminal", "process", target)
	if not process then
		return nil, err
	end
	if process.foreground and process.foreground.cwd then
		return process.foreground.cwd
	end
	for _, ancestor in ipairs(process.ancestors or {}) do
		if ancestor.cwd then
			return ancestor.cwd
		end
	end
	return nil, "could not find the pane's working directory"
end

local function contains(node, block_id)
	if not node then
		return false
	end
	if node.block_id then
		return node.block_id == block_id
	end
	return node.split ~= nil and (contains(node.split.before, block_id) or contains(node.split.after, block_id))
end

-- Returns the ID of the window holding the source pane, so a floating pane can
-- open over it even if another window is active, or nil if it isn't found.
function M.window(ctx)
	if not ctx.block_id then
		return nil
	end
	local view = rex.session.view{ session_id = ctx.session_id }
	for _, window in ipairs(view and view.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			if contains(layer.layout, ctx.block_id) then
				return window.window_id
			end
		end
	end
end

return M
