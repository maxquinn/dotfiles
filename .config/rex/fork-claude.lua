-- Fork Claude: copy the conversation of the Claude Code running in the source
-- pane into a new chat, opened in a new tab or a split beside it. The original
-- chat carries on untouched.
--
-- Claude records each running process's conversation in
-- ~/.claude/sessions/<pid>.json (not a documented interface), so the pane's
-- foreground PID leads to its session ID and directory. The new pane's shell
-- is typed `claude --resume <id> --fork-session`, rather than running Claude as
-- the pane's own command, so quitting leaves a prompt, and Rex resumes the
-- fork after a restart (it only resumes programs started from a shell).
--
-- Forking while Claude is mid-turn works too: the original keeps going, and
-- the fork starts from the transcript so far, with the unfinished turn shown
-- as interrupted.

local terminal = "com.superlogical.terminal"
local shell_flavor = "com.superlogical.terminal.shell"

-- Returns the Claude session record for the source pane, or raises an error.
local function claude_session(ctx)
  if not ctx.block_id then
    error("Fork Claude: no source pane", 0)
  end
  local proc = rex.block.call(terminal, "process", { session_id = ctx.session_id, block_id = ctx.block_id })
  local fg = proc and proc.foreground
  local name = fg and ((fg.argv0 or fg.name or ""):match("[^/]+$") or "")
  if not fg or name ~= "claude" then
    error("Fork Claude: this pane isn't running Claude Code", 0)
  end

  local f = io.open(os.getenv("HOME") .. "/.claude/sessions/" .. fg.pid .. ".json", "r")
  local info = f and rex.json.decode(f:read("*a"))
  if f then
    f:close()
  end
  -- The ID is typed into a shell, so only accept one that needs no quoting
  if not (info and type(info.sessionId) == "string" and info.sessionId:match("^[%x%-]+$")) then
    error("Fork Claude: can't find this Claude's session ID (has it just started?)", 0)
  end
  info.cwd = info.cwd or fg.cwd
  return info
end

local function fork_block(info)
  return rex.layout.block{
    flavor = shell_flavor,
    options = {
      cwd = info.cwd,
      initial_input = "claude --resume " .. info.sessionId .. " --fork-session\n",
    },
  }
end

rex.action{
  name = "fork_claude_tab",
  title = "Fork Claude in Tab",
  description = "Fork this pane's Claude Code conversation into a new tab.",
  category = "Pane",
  keywords = "claude fork branch conversation chat session",
  run = function(ctx)
    local info = claude_session(ctx)
    local created, err = rex.call("session.new_window", {
      session_id = ctx.session_id,
      window_label = "fork:" .. (info.name or "claude"),
      focus = true,
      layout = fork_block(info),
    })
    if not created then
      error("Fork Claude: " .. tostring(err), 0)
    end
    -- focus = true doesn't move the app; only key and palette requests can
    -- ask it to switch without Remote Control
    if created.window_id and (ctx.origin == "key" or ctx.origin == "palette") then
      rex.client.queue("session.select", { session_id = ctx.session_id, window_id = created.window_id })
    end
    return created
  end,
}

rex.action{
  name = "fork_claude_split",
  title = "Fork Claude in Split",
  description = "Fork this pane's Claude Code conversation into a split to the right.",
  category = "Pane",
  keywords = "claude fork branch conversation chat session pane",
  run = function(ctx)
    local info = claude_session(ctx)
    local created, err = rex.call("session.new_split", {
      session_id = ctx.session_id,
      anchor_block_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      focus = true,
      layout = fork_block(info),
    })
    if not created then
      error("Fork Claude: " .. tostring(err), 0)
    end
    return created
  end,
}
