-- Edit Scrollback in nvim: open the source pane's scrollback in nvim, in a
-- floating pane over its window that closes with nvim (tmux: prefix e).
-- scrollback.sh does the capturing, and scrollback-reflow.pl rejoins lines
-- that programs wrapped.

local pane = require("pane")
local terminal = "com.superlogical.terminal"
local config_dir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/rex"

-- Where the floating pane sits, as [x, y, w, h] fractions of the window.
local bounds = { 0.05, 0.05, 0.9, 0.9 }

rex.action{
  name = "scrollback_edit",
  title = "Edit Scrollback in nvim",
  category = "Pane",
  keywords = "scrollback history buffer copy editor nvim",
  run = function(ctx)
    if not ctx.block_id then
      error("no source pane")
    end
    -- The script uses the source pane's width to rejoin lines that programs
    -- wrapped.
    local size = rex.block.call(terminal, "size", { block_id = ctx.block_id })
    local columns = size and tostring(size.columns) or ""
    local float, err = rex.session.new_layer{
      session_id = ctx.session_id,
      window_id = pane.window(ctx),
      bounds = bounds,
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { config_dir .. "/scrollback.sh", ctx.block_id, ctx.session_id, columns } },
      },
    }
    if not float then
      error(err)
    end
    return float
  end,
}
