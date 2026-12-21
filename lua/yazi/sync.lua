local api = vim.api
local lsp = require('yazi.lsp')
local path = require('yazi.path')
local M = {}

local function warn(message)
  vim.notify('Yazi: ' .. message, vim.log.levels.WARN)
end

-- Match against the original names, never the result of a preceding bulk move.
local function rewriter(items)
  return function(name)
    local best
    for _, item in ipairs(items) do
      if (not best or #item.from > #best.from) and path.under(name, item.from) then best = item end
    end
    if not best then return name end
    if best.to then return best.to .. name:sub(#best.from + 1) end
  end
end

local function same(buf, name)
  return api.nvim_buf_is_valid(buf) and api.nvim_buf_get_name(buf) == name and vim.bo[buf].buftype == ''
end

local function replacement(batch)
  if batch.replacement and api.nvim_buf_is_valid(batch.replacement) then return batch.replacement end
  for _, buf in ipairs(batch.buffers) do
    if not batch.affected[buf] and api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted
      and vim.bo[buf].buftype == '' and api.nvim_buf_is_loaded(buf) then
      batch.replacement = buf
      return buf
    end
  end
  batch.replacement = api.nvim_create_buf(true, false)
  return batch.replacement
end

local function remove(batch, buf, from)
  if vim.bo[buf].modified then return warn('Deleted on disk; keeping unsaved buffer ' .. from) end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      if not same(buf, from) or vim.bo[buf].modified then return warn('Buffer changed: ' .. from) end
      if vim.wo[win].winfixbuf then return warn('Fixed window still shows ' .. from) end
      api.nvim_win_set_buf(win, replacement(batch))
    end
  end
  if same(buf, from) and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
    api.nvim_buf_delete(buf, { force = false })
  end
end

local function reload(buf)
  local views = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    views[win] = api.nvim_win_call(win, vim.fn.winsaveview)
  end
  api.nvim_buf_call(buf, function() vim.cmd('keepalt keepjumps edit') end)
  for win, view in pairs(views) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      api.nvim_win_call(win, function() vim.fn.winrestview(view) end)
    end
  end
end

local function rename(batch, buf, from, to)
  if batch.owners[to] or batch.targets[to] > 1 then
    return warn('Conflicting buffer names; leaving ' .. from .. ' unchanged instead of ' .. to)
  end
  for _, other in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_get_name(other) == to then return warn('Destination is now open: ' .. to) end
  end
  api.nvim_buf_set_name(buf, to)
  if not same(buf, to) then return end
  -- :file can leave a new unloaded alternate buffer behind.
  for _, other in ipairs(api.nvim_list_bufs()) do
    if not batch.original[other] and same(other, from) and not vim.bo[other].buflisted
      and not api.nvim_buf_is_loaded(other) then
      api.nvim_buf_delete(other, { force = false })
    end
  end
  if vim.bo[buf].modified then
    warn('Keeping unsaved changes at ' .. to .. '; writing may require overwrite confirmation')
  elseif api.nvim_buf_is_loaded(buf) and (vim.uv.fs_stat(to) or {}).type == 'file' then
    reload(buf)
  end
end

local function reconcile(rewrite)
  local batch = { buffers = api.nvim_list_bufs(), original = {}, owners = {}, targets = {}, affected = {} }
  for _, buf in ipairs(batch.buffers) do
    local name = api.nvim_buf_get_name(buf)
    batch.original[buf], batch.owners[name] = name, buf
    if vim.bo[buf].buftype == '' and name:sub(1, 1) == '/' then
      local new = rewrite(name)
      if name ~= new then
        batch.affected[buf] = true
        if new then batch.targets[new] = (batch.targets[new] or 0) + 1 end
      end
    end
  end
  for buf in pairs(batch.affected) do
    local from = batch.original[buf]
    if same(buf, from) then
      local to = rewrite(from)
      local ok, err
      if to then
        ok, err = pcall(lsp.rename, buf, from, to, function() rename(batch, buf, from, to) end)
      else
        ok, err = pcall(remove, batch, buf, from)
      end
      if not ok then warn(from .. ': ' .. tostring(err)) end
    end
  end
end

---@async
function M.apply(kind, items)
  local rewrite = rewriter(items)
  local recipients = lsp.before(kind, items)
  reconcile(rewrite)
  lsp.after(recipients)
  return rewrite
end

return M
