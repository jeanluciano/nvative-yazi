local uv = vim.uv
local local_path = require('yazi.path').local_path
local M = {}

local function operation(s, kind, body)
  local deleting = kind == 'trash' or kind == 'delete'
  local items, seen = {}, {}
  local function add(from, to)
    from = local_path(from)
    if not from or from == '/' then return end
    if not deleting then
      to = local_path(to)
      if not to or to == '/' or from == to then return end
    end
    local key = deleting and from or from .. '\0' .. to
    if seen[key] then return end
    seen[key] = true
    items[#items + 1] = { from = from, to = to }
  end

  if kind == 'rename' then
    add(body.from, body.to)
  elseif kind == 'move' and type(body.items) == 'table' then
    for _, item in ipairs(body.items) do
      if type(item) == 'table' then add(item.from, item.to) end
    end
  elseif kind == 'bulk-rename' and type(body.changes) == 'table' then
    for from, to in pairs(body.changes) do add(from, to) end
  elseif deleting and type(body.urls) == 'table' then
    for _, url in ipairs(body.urls) do add(url) end
  end
  if #items > 0 then s.on_event(deleting and 'delete' or 'rename', items) end
end

local function dispatch(s, stream, line)
  local kind, receiver, sender, json = line:match('^([^,]+),(%d+),(%d+),(.*)$')
  if not kind or (kind ~= 'hey' and (receiver ~= s.id or sender ~= s.id)) then return end
  local ok, body = pcall(vim.json.decode, json)
  if not ok or type(body) ~= 'table' then return end

  if kind == 'hey' then
    local peer = type(body.peers) == 'table' and body.peers[s.id]
    local abilities = type(peer) == 'table' and peer.abilities
    if not stream.ready and vim.islist(abilities) and vim.list_contains(abilities, 'dds-emit') then
      stream.ready = true
      s.on_event('ready')
    end
  elseif kind == 'cd' or kind == 'hover' then
    if type(body.tab) == 'number' and (type(body.url) == 'string' or (kind == 'hover' and body.url == vim.NIL)) then
      s.on_event(kind, body)
    end
  elseif kind == 'tab' then
    if type(body.id) == 'number' then s.on_event(kind, body) end
  elseif kind == 'nvim-quick-open' then
    if s.quick and type(body.url) == 'string' then s.on_event(kind, body) end
  elseif kind == 'rename' or kind == 'move' or kind == 'bulk-rename' or kind == 'delete' or kind == 'trash' then
    operation(s, kind, body)
  end
end

local function read(s, stream)
  while stream.fd do
    local chunk, err = uv.fs_read(stream.fd, 65536, stream.offset)
    if not chunk then error(err) end
    if chunk == '' then return end
    stream.offset = stream.offset + #chunk
    if stream.tail ~= '' then chunk = stream.tail .. chunk end
    local start = 1
    while stream.fd do
      local newline = chunk:find('\n', start, true)
      if not newline then break end
      dispatch(s, stream, chunk:sub(start, newline - 1))
      start = newline + 1
    end
    stream.tail = chunk:sub(start)
  end
end

-- A single reader owns the cursor across LSP waits. Notifications while it
-- is busy need no queue: the next read continues through the latest EOF.
local function consume(s, stream)
  while stream.watcher do
    vim.async.await(function(resume) stream.wake = resume end)
    if stream.error then error(stream.error) end
    read(s, stream)
  end
end

local function wake(stream)
  if stream.wake then
    vim.schedule(stream.wake)
    stream.wake = nil
  end
end

local function unwatch(stream)
  if not stream.watcher then return end
  stream.watcher:stop()
  stream.watcher:close()
  stream.watcher = nil
end

function M.close(s)
  local stream = s.stream
  if not stream then return end
  unwatch(stream)
  if stream.task then stream.task:close() end
  if stream.fd then uv.fs_close(stream.fd) end
  stream.fd, s.stream = nil, nil
end

function M.stop(s, done)
  local stream = s.stream
  if not stream then return done() end
  unwatch(stream)
  stream.task:on_complete(done)
  wake(stream)
end

function M.start(s)
  local file = s.dir .. '/events'
  local stream = { offset = 0, tail = '' }
  s.stream = stream
  stream.fd = assert(uv.fs_open(file, 'wx+', 384))
  stream.watcher = assert(uv.new_fs_event())
  assert(stream.watcher:start(file, {}, function(err, _, flags)
    if not stream.watcher then return end
    if err or flags.rename then stream.error = err or 'event file moved or removed' end
    wake(stream)
  end))
  stream.task = vim.async.run('Yazi events', consume, s, stream)
  stream.task:on_complete(function(err)
    if err and not s.closed then s.on_error('Reading Yazi events: ' .. tostring(err)) end
  end)
  local kinds = 'cd,hover,tab,rename,move,bulk-rename,delete,trash'
  if s.quick then kinds = kinds .. ',nvim-quick-open' end
  return {
    'sh', '-c', 'events=$1; shift; exec "$@" >"$events"', 'yazi-nvim', file,
    'yazi', '--client-id', s.id, '--chooser-file', s.dir .. '/chosen',
    '--local-events=' .. kinds, '--remote-events=hey', '--', unpack(s.entries),
  }
end

return M
