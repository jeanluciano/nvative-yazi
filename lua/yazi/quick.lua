local uv = vim.uv
local M = {}

function M.geometry()
  local tabs = vim.o.showtabline
  local row = (tabs == 2 or (tabs == 1 and vim.fn.tabpagenr('$') > 1)) and 1 or 0
  return {
    relative = 'editor', anchor = 'NW', row = row, col = 0,
    width = math.max(1, math.min(75, vim.o.columns - 2)),
    height = math.max(1, math.min(20, vim.o.lines - row - vim.o.cmdheight - 3)),
    border = 'single', style = 'minimal',
  }
end

local function config_home()
  local config, xdg = vim.env.YAZI_CONFIG_HOME, vim.env.XDG_CONFIG_HOME
  if config and config:sub(1, 1) == '/' then return config end
  if xdg and xdg:sub(1, 1) == '/' then return xdg .. '/yazi' end
  return vim.env.HOME .. '/.config/yazi'
end

local function scan(dir, visit)
  local request, err, code = uv.fs_scandir(dir)
  if not request then
    if code == 'ENOENT' and not uv.fs_lstat(dir) then return end
    error(err)
  end
  while true do
    local name = uv.fs_scandir_next(request)
    if not name then return end
    visit(name, dir .. '/' .. name)
  end
end

function M.prepare(session_dir)
  local source, config = config_home(), session_dir .. '/config'
  local plugins = config .. '/plugins'
  local owned = {}
  local function mkdir(dir)
    assert(uv.fs_mkdir(dir, 448)) -- 0700
    owned[#owned + 1] = { uv.fs_rmdir, dir }
  end
  local function link(target, path)
    assert(uv.fs_symlink(target, path))
    owned[#owned + 1] = { uv.fs_unlink, path }
  end
  local function cleanup()
    for i = #owned, 1, -1 do
      local remove, path = unpack(owned[i])
      local ok, err, code = remove(path)
      if not ok and code ~= 'ENOENT' then vim.notify(err, vim.log.levels.WARN) end
      owned[i] = nil
    end
  end

  local ok, err = pcall(function()
    local helper = vim.api.nvim_get_runtime_file('yazi/nvim-quick.yazi/main.lua', false)[1]
    assert(helper and vim.fn.filereadable(helper) == 1, 'Missing nvim-quick.yazi helper')
    mkdir(config)
    mkdir(plugins)
    local lines = { 'local function user_init(...)' }
    scan(source, function(name, path)
      if name == 'init.lua' then
        assert(assert(uv.fs_stat(path)).type == 'file', 'Expected a file: ' .. path)
        vim.list_extend(lines, vim.fn.readfile(path))
      elseif name ~= 'plugins' then
        link(path, config .. '/' .. name)
      end
    end)
    scan(source .. '/plugins', function(name, path)
      assert(name ~= 'nvim-quick.yazi', 'Yazi plugin name conflict: ' .. path)
      link(path, plugins .. '/' .. name)
    end)
    link(vim.fs.dirname(helper), plugins .. '/nvim-quick.yazi')
    vim.list_extend(lines, {
      'end',
      'user_init()',
      'rt.mgr.ratio = {0, 1, 2}',
      "for _, key in ipairs({'l', 'L'}) do",
      "  km.mgr.rules:insert(1, {on=key, run='plugin nvim-quick', desc='Enter or open in Neovim'})",
      'end',
    })
    -- Reserve the name before writing, including on case-insensitive filesystems.
    local init = config .. '/init.lua'
    local fd = assert(uv.fs_open(init, 'wx', 384))
    owned[#owned + 1] = { uv.fs_unlink, init }
    assert(uv.fs_close(fd))
    assert(vim.fn.writefile(lines, init) == 0, 'Cannot write ' .. init)
  end)
  if not ok then
    cleanup()
    error(err, 0)
  end
  return { YAZI_CONFIG_HOME = config }, cleanup
end

return M
