local api, uv = vim.api, vim.uv
local quick = require('yazi.quick')
local function eq(actual, expected)
  assert(vim.deep_equal(actual, expected), vim.inspect(actual) .. ' ~= ' .. vim.inspect(expected))
end

local columns, lines, tabs = vim.o.columns, vim.o.lines, vim.o.showtabline
vim.o.columns, vim.o.lines, vim.o.showtabline = 120, 50, 0
local win = api.nvim_open_win(api.nvim_create_buf(false, true), false, quick.geometry())
local function check_size(row, width, height)
  api.nvim_win_set_config(win, quick.geometry())
  local cfg = api.nvim_win_get_config(win)
  eq({ cfg.relative, cfg.anchor, cfg.col, cfg.row, cfg.width, cfg.height },
    { 'editor', 'NW', 0, row, width, height })
end
check_size(0, 75, 20)
vim.o.columns, vim.o.lines, vim.o.showtabline = 48, 15, 2
check_size(1, 46, 11 - vim.o.cmdheight)
vim.o.showtabline = 1
check_size(0, 46, 12 - vim.o.cmdheight)
vim.cmd.tabnew()
check_size(1, 46, 11 - vim.o.cmdheight)
vim.cmd.tabclose()
api.nvim_win_close(win, true)
vim.o.columns, vim.o.lines, vim.o.showtabline = columns, lines, tabs

local old_config, old_xdg = vim.env.YAZI_CONFIG_HOME, vim.env.XDG_CONFIG_HOME
local session = vim.fn.tempname()
assert(uv.fs_mkdir(session, 448))
local config = session .. '/config'
local function prepare()
  local env, cleanup = quick.prepare(session)
  eq(env, { YAZI_CONFIG_HOME = config })
  for _, dir in ipairs({ config, config .. '/plugins' }) do
    local stat = assert(uv.fs_lstat(dir))
    eq({ stat.type, stat.mode % 512 }, { 'directory', 448 })
  end
  eq(uv.fs_stat(config .. '/plugins/nvim-quick.yazi/main.lua').type, 'file')
  assert(loadfile(config .. '/init.lua'))
  return cleanup
end
local function expect_failure(pattern)
  local ok, err = pcall(quick.prepare, session)
  assert(not ok and tostring(err):match(pattern), tostring(err))
  eq(vim.fn.readdir(session), {})
end

vim.env.YAZI_CONFIG_HOME = 'relative'
vim.env.XDG_CONFIG_HOME = session .. '/missing'
local cleanup = prepare()
cleanup()
eq(vim.fn.readdir(session), {})

local xdg = vim.fn.tempname()
local source = xdg .. '/yazi'
local plugin = source .. '/plugins/other.yazi'
vim.fn.mkdir(plugin, 'p')
local original = xdg .. '/original.toml'
local settings = { '[mgr]', 'ratio = [1, 4, 3]' }
local init = { 'local args = {...}', 'return args' }
vim.fn.writefile(settings, original)
assert(uv.fs_symlink(original, source .. '/yazi.toml'))
vim.fn.writefile(init, source .. '/init.lua')
vim.fn.writefile({ 'return {}' }, plugin .. '/main.lua')
local function unchanged()
  eq(uv.fs_readlink(source .. '/yazi.toml'), original)
  eq(vim.fn.readfile(original), settings)
  eq(vim.fn.readfile(source .. '/init.lua'), init)
  eq(vim.fn.readfile(plugin .. '/main.lua'), { 'return {}' })
end
vim.env.XDG_CONFIG_HOME = xdg
cleanup = prepare()
eq(vim.env.YAZI_CONFIG_HOME, 'relative')
eq(uv.fs_readlink(config .. '/yazi.toml'), source .. '/yazi.toml')
eq(uv.fs_readlink(config .. '/plugins/other.yazi'), plugin)
eq(uv.fs_lstat(config .. '/init.lua').type, 'file')
cleanup()
eq(vim.fn.readdir(session), {})
unchanged()

vim.env.YAZI_CONFIG_HOME, vim.env.XDG_CONFIG_HOME = source, old_xdg
local conflict = source .. '/plugins/nvim-quick.yazi'
assert(uv.fs_mkdir(conflict, 448))
expect_failure('nvim%-quick%.yazi')
eq(uv.fs_stat(conflict).type, 'directory')
unchanged()
assert(uv.fs_rmdir(conflict))
if uv.getuid() ~= 0 then
  assert(uv.fs_chmod(source, 0))
  expect_failure('EACCES')
  assert(uv.fs_chmod(source, 448))
end
unchanged()
vim.env.YAZI_CONFIG_HOME = old_config
assert(uv.fs_rmdir(session))
vim.fn.delete(xdg, 'rf')
