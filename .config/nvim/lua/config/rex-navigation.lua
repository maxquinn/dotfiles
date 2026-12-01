-- Inside Rex, ctrl+h/j/k/l move between Neovim's splits and, at the edge, on
-- to the neighbouring Rex pane. Rex hands these keys to Neovim when it is the
-- pane's program (see ~/.config/rex/navigation.lua). Outside Rex, LazyVim's
-- own ctrl+h/j/k/l split mappings stay as they are.
--
-- Loaded from keymaps.lua, so these replace LazyVim's mappings.

if not vim.env.REX_BLOCK then
  return
end

local function navigate(wincmd, direction)
  return function()
    local win = vim.api.nvim_get_current_win()
    vim.cmd.wincmd(wincmd)
    if vim.api.nvim_get_current_win() == win then
      -- Rex uses the session that holds $REX_BLOCK
      vim.system({ "rex", "focus", direction, "--wrap" })
    end
  end
end

for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  vim.keymap.set("n", "<C-" .. key .. ">", navigate(key, direction), {
    desc = "Go to the window or Rex pane " .. (key == "j" and "below" or key == "k" and "above" or "on the " .. direction),
  })
end
