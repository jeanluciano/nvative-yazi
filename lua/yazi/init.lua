local api, uv = vim.api, vim.uv
local path = require('yazi.path')
local events = require('yazi.events')
local view = require('yazi.view')
local actions = require('yazi.actions')
local M = {}
local active, last

local function warn(message)
  vim.notify('Yazi: ' .. message, vim.log.levels.WARN)
end

local function geometry(s)
  if s.quick then return require('yazi.quick').geometry() end
  local cols, lines = vim.o.columns, vim.o.lines
  local w = math.max(1, math.min(math.floor(cols * 0.8), cols - 2))
  local h = math.max(1, math.min(math.floor(lines * 0.8), lines - 2))
  return { relative = 'editor', style = 'minimal', border = 'rounded', width = w, height = h,
    row = math.max(0, math.floor((lines - h) / 2) - 1), col = math.max(0, math.floor((cols - w) / 2) - 1) }
end

local function target(s)
  if path.can_open(s.origin) then return s.origin end
  if api.nvim_tabpage_is_valid(s.origin_tab) then
    for _, win in ipairs(api.nvim_tabpage_list_wins(s.origin_tab)) do
      if path.ordinary(win) and not vim.wo[win].winfixbuf then return win end
    end
  end
end

local function chosen(s)
  local files = {}
  local name = s.dir .. '/chosen'
  if vim.fn.filereadable(name) == 1 then
    for _, line in ipairs(vim.fn.readfile(name, 'b')) do
      if line ~= '' then
        local file = path.local_path(line)
        if file and uv.fs_stat(file) then
          files[#files + 1] = file
        else
          warn('Invalid or missing selection: ' .. line)
        end
      end
    end
  end
  return files
end

local function release(s, code)
  if s.closed then return end
  s.closed = true
  local success = code == 0 and not s.aborted
  local files = success and chosen(s) or {}
  local tab = s.tabs[s.tab]
  if success and tab and not s.quick then last = { cwd = tab.cwd, hover = tab.last } end
  events.close(s)
  if s.cleanup then s.cleanup() end
  if s.dir then
    uv.fs_unlink(s.dir .. '/events')
    uv.fs_unlink(s.dir .. '/chosen')
    uv.fs_rmdir(s.dir)
  end
  if s.group then api.nvim_del_augroup_by_id(s.group) end
  view.refresh(s, true)
  if s.win and api.nvim_win_is_valid(s.win) then pcall(api.nvim_win_close, s.win, true) end
  if s.buf and api.nvim_buf_is_valid(s.buf) then pcall(api.nvim_buf_delete, s.buf, { force = true }) end
  active = nil
  if s.shutdown or s.dismissed then return end
  if not success and not s.aborted then warn('Exited with status ' .. code) end
  local win = target(s)
  if win then api.nvim_set_current_win(win) end
  if #files > 0 then
    if not win then s.action = 'quickfix' end
    actions.finish(s, files)
  end
end

local function abort(s, shutdown)
  if s.closed then return end
  s.aborted = true
  if s.job and s.job > 0 and not s.exited then pcall(vim.fn.jobstop, s.job) end
  if shutdown or not s.job or s.job <= 0 then
    s.shutdown = shutdown
    release(s)
  end
end

local function dispatch(s, kind, body)
  if s.closed then return end
  if kind == 'ready' then
    s.ready = true
    if s.pending and not s.aborted then actions.send(s) end
  elseif kind == 'rename' or kind == 'delete' then
    view.refresh(s, true)
    local rewrite = require('yazi.sync').apply(kind, body)
    if not s.closed then view.rewrite(s, rewrite) end
  elseif kind == 'nvim-quick-open' then
    -- Neovim can copy window options from a split showing the target buffer.
    view.refresh(s, true)
    if not s.aborted then actions.quick_open(s, body.url) end
    view.refresh(s)
  else
    view.update(s, kind, body)
  end
end

local function launch(s)
  local dir = vim.fn.tempname()
  assert(uv.fs_mkdir(dir, 448))
  s.dir = dir
  local env
  if s.quick then env, s.cleanup = require('yazi.quick').prepare(dir) end
  s.on_event = function(kind, body) dispatch(s, kind, body) end
  s.on_error = function(reason)
    if not s.closed then
      warn(reason)
      abort(s)
    end
  end
  local argv = events.start(s)
  api.nvim_set_hl(0, 'YaziHover', { default = true, link = 'Visual' })
  s.buf = api.nvim_create_buf(false, true)
  s.win = api.nvim_open_win(s.buf, true, geometry(s))
  s.group = api.nvim_create_augroup('YaziSession', {})
  api.nvim_create_autocmd('VimResized', { group = s.group, callback = function()
    if not api.nvim_win_is_valid(s.win) then return end
    local config = geometry(s)
    api.nvim_win_set_config(s.win, config)
    if s.job and not s.exited then vim.fn.jobresize(s.job, config.width, config.height) end
  end })
  -- Wait for the window switch to finish; opening a file behind the picker
  -- can temporarily enter another window without giving it focus.
  api.nvim_create_autocmd('WinLeave', { group = s.group, buffer = s.buf, callback = vim.schedule_wrap(function()
    if s.closed or s.aborted or api.nvim_get_current_win() == s.win then return end
    s.dismissed = true
    abort(s)
  end) })
  api.nvim_create_autocmd('WinClosed', { group = s.group, pattern = tostring(s.win), callback = function() abort(s) end })
  api.nvim_create_autocmd('BufWipeout', { group = s.group, buffer = s.buf, callback = function() abort(s) end })
  api.nvim_create_autocmd('VimLeavePre', { group = s.group, callback = function() abort(s, true) end })
  s.job = vim.fn.jobstart(argv, { term = true, env = env, on_exit = function(_, code)
    if s.closed then return end
    s.exited = true
    events.stop(s, function() release(s, code) end)
  end })
  if s.job <= 0 then error('Could not start yazi') end
  actions.bind(s)
  vim.cmd.startinsert()
end

function M.open(mode)
  if vim.fn.has('nvim-0.13') == 0 then return warn('Neovim 0.13 or newer is required') end
  if active then
    if active.win and api.nvim_win_is_valid(active.win) then
      api.nvim_set_current_win(active.win)
      vim.cmd.startinsert()
    end
    return
  end
  for _, program in ipairs({ 'yazi', 'ya', 'sh' }) do
    if vim.fn.executable(program) == 0 then return warn('Missing executable: ' .. program) end
  end
  local entries, visible, base, reveal = path.entries(mode, last)
  local s = { origin = api.nvim_get_current_win(), origin_tab = api.nvim_get_current_tabpage(),
    id = string.format('%.0f', uv.hrtime()), quick = mode == 'quick', entries = entries,
    visible = visible, base = base, reveal = reveal, tabs = {}, highlights = {} }
  active = s
  local ok, err = pcall(launch, s)
  if not ok then
    abort(s)
    warn(err)
  end
end

return M
