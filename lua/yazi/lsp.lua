local api, lsp = vim.api, vim.lsp
local async = vim.async
local path = require('yazi.path')
local M = {}

local function warn(client, reason)
  vim.notify('Yazi (' .. client.name .. '): ' .. tostring(reason), vim.log.levels.WARN)
end

local function covers(client, name, descendants)
  if client.workspace_folders and #client.workspace_folders > 0 then
    for _, folder in ipairs(client.workspace_folders) do
      local root = path.local_path(folder.uri)
      if root and path.under(name, root) then return true end
    end
    return false
  end
  local root = client.root_dir or client.config.root_dir
  if type(root) == 'string' then return path.under(name, root) end
  for buf in pairs(client.attached_buffers) do
    local file = api.nvim_buf_get_name(buf)
    if file == name or (descendants and path.under(file, name)) then return true end
  end
  return false
end

local function file_type(item)
  local stat = item.to and vim.uv.fs_stat(item.to)
  if stat then return stat.type == 'directory' and 'folder' or 'file' end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if name == item.from then return 'file' end
    if path.under(name, item.from) then return 'folder' end
  end
end

local function matches(filters, item)
  for _, filter in ipairs(filters) do
    local p = filter.pattern
    if (not filter.scheme or filter.scheme == 'file') and p and (not p.matches or p.matches == file_type(item)) then
      local fold = p.options and p.options.ignoreCase and vim.fn.tolower or function(x) return x end
      local pattern = vim.glob.to_lpeg(fold(p.glob))
      if pattern:match(fold(item.from)) or (item.to and pattern:match(fold(item.to))) then return true end
    end
  end
end

local function operation(client, key, items)
  local method = 'workspace/' .. key .. 'Files'
  local options = vim.tbl_get(client.server_capabilities, 'workspace', 'fileOperations', key)
  if not options or not options.filters or not client:supports_method(method) then return end
  local files = {}
  for _, item in ipairs(items) do
    if (covers(client, item.from, true) or (item.to and covers(client, item.to, true))) and matches(options.filters, item) then
      local uri = vim.uri_from_fname(item.from)
      files[#files + 1] = item.to and { oldUri = uri, newUri = vim.uri_from_fname(item.to) } or { uri = uri }
    end
  end
  if #files > 0 then return { client = client, method = method, params = { files = files } } end
end

-- Yazi already moved these files. While their old buffer names are needed
-- for will* edits, Neovim 0.13's watcher can observe the removal first.
local function snapshot(items)
  local ticks, pending = {}, {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      local name = api.nvim_buf_get_name(buf)
      ticks[name] = { buf = buf, tick = api.nvim_buf_get_changedtick(buf) }
      for _, item in ipairs(items) do
        if path.under(name, item.from) then
          pending[#pending + 1] = api.nvim_create_autocmd('FileChangedShell', {
            buffer = buf,
            callback = function(ev)
              if vim.v.fcs_reason ~= 'deleted' or api.nvim_buf_get_name(ev.buf) ~= name then
                vim.v.fcs_choice = 'ask'
              end
            end,
          })
          break
        end
      end
    end
  end
  return ticks, pending
end

local function position(p)
  return type(p.line) == 'number' and p.line >= 0 and type(p.character) == 'number' and p.character >= 0
end

-- Check the complete response before handing it to Neovim: resource operations
-- in documentChanges would otherwise change files a second time.
local function apply(client, result, ticks, edited)
  local pending = {}
  local function validate(uri, edits, version)
    local name = path.local_path(uri)
    assert(name and vim.startswith(uri, 'file:///') and covers(client, name), 'Nonlocal or out-of-scope workspace edit')
    assert(not edited[name] and not pending[name], 'Conflicting workspace edits: ' .. name)
    local saved = ticks[name]
    if saved then
      local buf = saved.buf
      assert(api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_name(buf) == name
        and api.nvim_buf_get_changedtick(buf) == saved.tick, 'Stale workspace edit: ' .. name)
      assert(version == nil or version == vim.NIL or version == lsp.util.buf_versions[buf], 'Stale document version')
    else
      assert((vim.uv.fs_stat(name) or {}).type == 'file' and (version == nil or version == vim.NIL), 'Missing or versioned target: ' .. name)
      for _, buf in ipairs(api.nvim_list_bufs()) do
        assert(not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_name(buf) ~= name, 'Document opened during request')
      end
    end
    assert(vim.islist(edits), 'Invalid text edits')
    for _, edit in ipairs(edits) do
      assert(type(edit.newText) == 'string' and position(edit.range.start) and position(edit.range['end']), 'Invalid text edit')
    end
    pending[name] = true
  end
  if result.documentChanges then
    assert(not result.changes and vim.islist(result.documentChanges), 'Invalid document changes')
    for _, change in ipairs(result.documentChanges) do
      assert(not change.kind, 'Refusing LSP resource operation')
      validate(change.textDocument.uri, change.edits, change.textDocument.version)
    end
  elseif result.changes then
    for uri, edits in pairs(result.changes) do validate(uri, edits) end
  end
  if next(pending) then
    lsp.util.apply_workspace_edit(result, client.offset_encoding)
    for name in pairs(pending) do edited[name] = true end
  end
end

-- Only the requests overlap. The caller still applies edits in client order.
local function request(op)
  local ok, err, result = async.pawait(function(done)
    local answered = false
    local sent, id = op.client:request(op.method, op.params, function(failure, response)
      answered = true
      done(failure, response)
    end)
    if not sent then return done('Could not send ' .. op.method) end
    return {
      close = function(_, closed)
        if not answered and id then op.client:cancel_request(id) end
        closed()
      end,
    }
  end)
  if not ok or err then
    op.error = type(err) == 'table' and err.message or err
  else
    op.result = result
  end
end

local function collect(requests)
  for _, op in ipairs(requests) do async.run(request, op) end
end

local function await_requests(requests)
  local ok, err = pcall(async.timeout, 1000, async.run(collect, requests))
  -- Cancelling the deadline timer can resume us in a libuv close callback.
  async.await(vim.schedule)
  if not ok then vim.notify('Yazi: LSP file operations: ' .. tostring(err), vim.log.levels.WARN) end
end

---@async
function M.before(kind, items)
  local clients = lsp.get_clients()
  table.sort(clients, function(a,b) return a.id < b.id end)
  local suffix = kind == 'rename' and 'Rename' or 'Delete'
  local requests, recipients = {}, {}
  for _, client in ipairs(clients) do
    for prefix, list in pairs({ will = requests, did = recipients }) do
      local ok, op = pcall(operation, client, prefix .. suffix, items)
      if ok then list[#list + 1] = op else warn(client, op) end
    end
  end
  if #requests == 0 then return recipients end
  -- Disk changes already happened. A failed request cannot veto local sync.
  local ticks, pending = snapshot(items)
  local ok, err = pcall(await_requests, requests)
  for _, id in ipairs(pending) do pcall(api.nvim_del_autocmd, id) end
  if not ok then error(err, 0) end
  local edited = {}
  for _, op in ipairs(requests) do
    if op.error then
      warn(op.client, op.error)
    elseif op.result and op.result ~= vim.NIL then
      local applied, reason = pcall(apply, op.client, op.result, ticks, edited)
      if not applied then warn(op.client, reason) end
    end
  end
  return recipients
end

function M.after(recipients)
  for _, op in ipairs(recipients) do
    local ok, sent = pcall(op.client.notify, op.client, op.method, op.params)
    if not ok or not sent then warn(op.client, 'Failed to send ' .. op.method) end
  end
end

function M.rename(buf, from, to, change)
  local clients = lsp.get_clients({ bufnr = buf })
  if #clients == 0 then return change() end
  local ok, err = pcall(function()
    for _, client in ipairs(clients) do lsp.buf_detach_client(buf, client.id) end
    assert(api.nvim_buf_get_name(buf) == from, 'Buffer changed during detach')
    change()
  end)
  if api.nvim_buf_is_loaded(buf) then
    local name = api.nvim_buf_get_name(buf)
    for _, client in ipairs(clients) do
      local rootless = not client.root_dir and not client.config.root_dir and not (client.workspace_folders or {})[1]
      if not client:is_stopped() and not lsp.buf_is_attached(buf, client.id)
        and (name == from or (name == to and (rootless or covers(client, to)))) then
        local attached, reason = pcall(lsp.buf_attach_client, buf, client.id)
        if not attached or not reason then warn(client, 'Failed to reattach ' .. name) end
      end
    end
  end
  if not ok then error(err) end
end

return M
