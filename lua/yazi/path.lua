local api, uv = vim.api, vim.uv
local M = {}

function M.local_path(value)
  if type(value) ~= 'string' or value:find('\0', 1, true) then return end
  if value:match('^file:///') then
    local ok, decoded = pcall(vim.uri_to_fname, value)
    if not ok or decoded:find('\0', 1, true) then return end
    value = decoded
  elseif value:match('^search://') or value:match('^fd://') then
    value = value:match('^%a+://.-/(/.*)$')
  end
  if value and value:sub(1, 1) == '/' then
    return vim.fs.normalize(value, { expand_env = false })
  end
end

function M.under(path, root)
  return path == root or root == '/' or vim.startswith(path, root .. '/')
end

function M.relative(base, target)
  local a, b = vim.split(base, '/', { trimempty = true }), vim.split(target, '/', { trimempty = true })
  local i = 1
  while a[i] and a[i] == b[i] do i = i + 1 end
  local parts = {}
  for _ = i, #a do parts[#parts + 1] = '..' end
  for j = i, #b do parts[#parts + 1] = b[j] end
  return #parts == 0 and '.' or table.concat(parts, '/')
end

local function is_split(win)
  return api.nvim_win_is_valid(win) and api.nvim_win_get_config(win).relative == ''
end

function M.ordinary(win)
  return is_split(win) and vim.bo[api.nvim_win_get_buf(win)].buftype == ''
end

-- A dashboard can receive an edit without being a file to list or highlight.
function M.can_open(win)
  if not is_split(win) or vim.wo[win].winfixbuf then return false end
  local buf = vim.bo[api.nvim_win_get_buf(win)]
  return buf.buftype == '' or (buf.buftype == 'nofile' and not buf.modified)
end

local function file(win)
  if not M.ordinary(win) then return end
  local buf = api.nvim_win_get_buf(win)
  if not vim.bo[buf].buflisted then return end
  local path = M.local_path(api.nvim_buf_get_name(buf))
  local stat = path and uv.fs_stat(path)
  if stat and stat.type == 'file' then return path end
end

local function selection(current, cwd)
  local fn = vim.fn
  local lines = fn.getregion(fn.getpos('v'), fn.getpos('.'), { type = fn.mode() })
  local text = vim.trim(lines[1] or '')
  if text == '' then return end
  if vim.startswith(text, '~/') then text = vim.env.HOME .. text:sub(2) end
  if current and not text:match('^/') then
    local path = M.local_path(vim.fs.dirname(current) .. '/' .. text)
    if path and uv.fs_stat(path) then return path end
  end
  local path = M.local_path(text:match('^/') and text or cwd .. '/' .. text)
  if path and uv.fs_stat(path) then return path end
end

function M.entries(mode, last)
  local origin = api.nvim_get_current_win()
  local cwd, current = vim.fn.getcwd(), file(origin)
  if mode == 'quick' then
    return { current or cwd }, {}, current and vim.fs.dirname(current) or cwd
  end
  local first, reveal
  if mode == 'cwd' then
    first = cwd
  elseif mode == 'visual' then
    first = selection(current, cwd)
  elseif mode == 'toggle' and last then
    local stat = last.hover and uv.fs_stat(last.hover)
    if stat and stat.type == 'file' then
      first = last.hover
    elseif stat and stat.type == 'directory' then
      first, reveal = vim.fs.dirname(last.hover), last.hover
    elseif last.cwd and (uv.fs_stat(last.cwd) or {}).type == 'directory' then
      first = last.cwd
    end
  end
  first = first or current or cwd
  local directory = first == cwd or (first ~= current and (uv.fs_stat(first) or {}).type == 'directory')
  local base = directory and first or vim.fs.dirname(first)
  local entries, visible, seen = { first }, {}, {}
  local function add(path)
    if not path or seen[path] then return end
    seen[path] = true
    visible[#visible + 1] = path
    if first ~= path and #entries < 9 then entries[#entries + 1] = path end
  end
  add(current)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if win ~= origin then add(file(win)) end
  end
  return entries, visible, base, reveal
end

return M
