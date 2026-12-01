-- Report sessions to Rex so it can resume Neovim (see lua/config/rex.lua).
-- First, so its token is cleared before any plugin starts a process.
require("config.rex")

-- bootstrap lazy.nvim, LazyVim and your plugins
require("config.lazy")
