local api = vim.api
local path = require('yazi.path')
local M = {}

local function warn(message)
  vim.notify('Yazi: ' .. message, vim.log.levels.WARN)
end

function M.open_file(action, file)
  if action == 'edit' and api.nvim_buf_get_name(0) == file then return end
  api.nvim_cmd({ cmd = action, args = { file }, magic = { file = false, bar = false } }, {})
end

function M.quick_open(s, url)
  local file = path.local_path(url)
  if not s.quick or not file or (vim.uv.fs_stat(file) or {}).type ~= 'file' then return end
  if not path.can_open(s.origin) then return warn('Original window cannot open a file') end
  local ok, err = pcall(api.nvim_win_call, s.origin, function() M.open_file('edit', file) end)
  if not ok then warn(err) end
end

local function fail(s, pending, message)
  if s.pending ~= pending or s.closed or s.exited then return end
  s.pending, s.action = nil, nil
  warn(message)
end

function M.send(s)
  local pending = s.pending
  local argv = { 'ya', 'emit-to', s.id, pending.file and 'reveal' or 'open' }
  if pending.file then
    vim.list_extend(argv, { '--raw', pending.file })
  end
  local ok, err = pcall(vim.system, argv, { timeout = 1000, text = true }, vim.schedule_wrap(function(result)
    if result.code ~= 0 then
      fail(s, pending, 'Directed action failed: ' .. (result.stderr or result.code))
    elseif pending.file and s.pending == pending then
      s.pending = nil
    end
  end))
  if not ok then fail(s, pending, err) end
end

local function queue(s, action, file)
  if s.pending or s.closed or s.exited then return end
  local pending = { file = file }
  s.pending, s.action = pending, action
  vim.defer_fn(function() fail(s, pending, 'Directed action timed out') end, 1000)
  if s.ready then M.send(s) end
end

function M.bind(s)
  local opts = { buffer = s.buf, silent = true }
  for key, action in pairs({ v = 'vsplit', x = 'split', t = 'tabedit', q = 'quickfix', y = 'copy' }) do
    vim.keymap.set('t', '<C-' .. key .. '>', function() queue(s, action) end, opts)
  end
  if not s.quick then
    vim.keymap.set('t', '<Tab>', function()
      if #s.visible == 0 then return end
      local tab = s.tabs[s.tab]
      local index = 0
      for i, file in ipairs(s.visible) do
        if tab and file == tab.hover then index = i; break end
      end
      queue(s, nil, s.visible[index % #s.visible + 1])
    end, opts)
    if s.reveal then queue(s, nil, s.reveal) end
  end
end

function M.finish(s, files)
  local action = s.action or (#files > 1 and 'quickfix' or 'edit')
  if action == 'copy' then
    local lines = {}
    for i, file in ipairs(files) do lines[i] = path.relative(s.base, file) end
    local text = table.concat(lines, '\n')
    vim.fn.setreg('"', text)
    if vim.fn.has('clipboard') == 1 then vim.fn.setreg('+', text) end
  elseif action == 'quickfix' then
    local items = {}
    for i, file in ipairs(files) do items[i] = { filename = file, lnum = 1, col = 1, text = file } end
    vim.fn.setqflist({}, ' ', { nr = '$', title = 'Yazi', items = items })
    vim.cmd.copen()
  else
    for _, file in ipairs(files) do
      if (vim.uv.fs_stat(file) or {}).type == 'file' then
        local ok, err = pcall(M.open_file, action, file)
        if not ok then warn(err) end
      end
    end
  end
end

return M
