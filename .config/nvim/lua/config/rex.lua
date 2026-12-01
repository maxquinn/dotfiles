-- Let Rex start this Neovim again after a Rex server restart.
--
-- Rex resumes a program that reported how to start it again (the Program
-- Resume Protocol, OSC 7577) and that a trust rule in ~/.config/rex/init.lua
-- allows. Inside Rex, this Neovim keeps its own session file up to date as you
-- work and reports `nvim -S <that file>`. Quitting Neovim normally clears the
-- record, so a Neovim you closed on purpose doesn't come back.
--
-- The session files are separate from persistence.nvim's for two reasons:
-- - persistence.nvim names files with % for each /. -S runs :source, which
--   expands %, so those names fail (E499). Escaping them as \% breaks Rex's
--   check of the file at restore (files_differ), so these names have no %.
-- - Each Neovim gets its own file, as the protocol advises, so two in one
--   directory don't restore each other. A resumed Neovim keeps its file.
--
-- Loaded from init.lua before lazy.nvim, so the token is cleared before any
-- plugin or language server starts a child process that could reuse it.

local token = vim.env.OSC7577_TOKEN
vim.env.OSC7577_TOKEN = nil
if not token then
  return
end

-- Must match the nvim trust rule in ~/.config/rex/init.lua
local dir = vim.fn.stdpath("state") .. "/rex-sessions"
vim.fn.mkdir(dir, "p")

-- The file this Neovim was resumed from, if any (Rex starts `nvim -S <file>`)
local file
for i, a in ipairs(vim.v.argv) do
  if a == "-S" and vim.v.argv[i + 1] and vim.startswith(vim.v.argv[i + 1], dir .. "/") then
    file = vim.v.argv[i + 1]
  end
end
if not file then
  -- Only characters that need no escaping in a shell or an Ex command
  local name = vim.fn.fnamemodify(vim.fn.getcwd(), ":t"):gsub("[^%w._-]", "_")
  local id = vim.fn.sha256(vim.uv.hrtime() .. ":" .. vim.uv.os_getpid()):sub(1, 12)
  file = ("%s/%s-%s.vim"):format(dir, name, id)
end

-- Drop files no Neovim has written for 30 days. A running Neovim rewrites its
-- file as you work, and a resumed one keeps using its own.
for name, kind in vim.fs.dir(dir) do
  local path = dir .. "/" .. name
  local stat = kind == "file" and vim.uv.fs_stat(path)
  if stat and path ~= file and os.time() - stat.mtime.sec > 30 * 24 * 3600 then
    os.remove(path)
  end
end

local function report()
  local argv = { "nvim", "-S", file }
  for i, a in ipairs(argv) do
    argv[i] = vim.base64.encode(a)
  end
  -- The PID is the TUI process (this server's parent), the terminal's
  -- foreground program.
  local body = ("pid=%d:time=%d:argv=%s"):format(vim.uv.os_getppid(), os.time(), table.concat(argv, ","))
  local mac = vim.fn.sha256(body .. ":" .. token)
  io.stderr:write("\27]7577;", body, ":mac=", mac, "\27\\")
end

-- The same buffers persistence.nvim requires before its quit-time save, so a
-- `git commit` editor or a bare dashboard never gets a session.
local function has_file_buffer()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.bo[b].buftype == ""
      and vim.api.nvim_buf_get_name(b) ~= ""
      and not vim.tbl_contains({ "gitcommit", "gitrebase", "jj" }, vim.bo[b].filetype)
    then
      return true
    end
  end
  return false
end

local function save()
  -- Respect "don't save this session" (persistence.stop(), <leader>qd).
  -- g:SessionLoad is set while a session file is being sourced, so a session
  -- being restored is never overwritten halfway through.
  local persistence = package.loaded.persistence
  if (persistence and not persistence.active()) or vim.g.SessionLoad or not has_file_buffer() then
    return
  end
  -- mksession sets v:this_session; keep persistence.nvim's quit-time save
  -- and anything else that reads it unaffected.
  local this_session = vim.v.this_session
  local ok = pcall(vim.cmd.mksession, { vim.fn.fnameescape(file), bang = true })
  vim.v.this_session = this_session
  if ok then
    report()
  end
end

local timer = assert(vim.uv.new_timer())
vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost" }, {
  group = vim.api.nvim_create_augroup("RexResume", { clear = true }),
  callback = function()
    -- Coalesce bursts, such as a picker opening several buffers.
    timer:start(1000, 0, vim.schedule_wrap(save))
  end,
})
