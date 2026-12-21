local uv = vim.uv
local events = require('yazi.events')
local id = '9007199254740993'
local addr = ',' .. id .. ',' .. id .. ','

local function run(quick)
  local dir = vim.fn.tempname()
  assert(uv.fs_mkdir(dir, 448))
  local received, errors = {}, {}
  local s = {
    id = id, dir = dir, quick = quick, entries = { '/a, b' },
    on_error = function(err) errors[#errors + 1] = err end,
    on_event = function(kind, body) received[#received + 1] = { kind, body } end,
  }
  local argv = events.start(s)
  local file = dir .. '/events'
  assert(argv[#argv] == '/a, b' and argv[5] == file)
  assert((argv[11]:find('nvim-quick-open', 1, true) ~= nil) == quick)
  local function append(text)
    local fd = assert(uv.fs_open(file, 'a', 384))
    assert(uv.fs_write(fd, text, -1) == #text)
    assert(uv.fs_close(fd))
  end
  local function expect(expected)
    assert(#errors == 0, vim.inspect(errors))
    assert(vim.deep_equal(received, expected), vim.inspect(received))
    received = {}
  end
  append('cd' .. addr .. '{"tab":2,"url":"/a, b"}\nhover' .. addr .. '{"tab":2,"url":')
  assert(vim.wait(2000, function() return #received > 0 end))
  expect({ { 'cd', { tab = 2, url = '/a, b' } } })
  local hey = 'hey,0,31,{"peers":{"' .. id .. '":{"abilities":["other","dds-emit"]}}}'
  append(table.concat({
    'null}', 'broken', 'tab' .. addr .. '{bad json}', 'unknown' .. addr .. '{}',
    'hey,0,31,{"peers":{"1":{"abilities":["dds-emit"]}}}',
    'hover,0,' .. id .. ',{"tab":2,"url":"/abc"}',
    'tab,' .. id .. ',9007199254740992,{"id":2}',
    'tab' .. addr .. '{"id":3}', hey, hey,
    'rename' .. addr .. '{"from":"/src","to":"file:///new%20file"}',
    'move' .. addr .. '{"items":[null,{"from":"/a"},{"from":"/b","to":"ssh://host/x"},'
      .. '{"from":"/b","to":"/b"},{"from":"/b","to":"/"},{"from":"/b","to":"/c"},'
      .. '{"from":"/b","to":"/c"},{"from":"/c","to":"/d"}]}',
    'bulk-rename' .. addr .. '{"changes":{"/a":"/b","/":"/bad","/x":null}}',
    'delete' .. addr .. '{"urls":["/a","file:///a",null,"/","/b","ssh://host/x"]}',
    'nvim-quick-open,0,' .. id .. ',{"url":"/wrong"}',
    'nvim-quick-open' .. addr .. '{"url":"/target"}',
    'trash' .. addr .. '{"urls":["/z"]}', '',
  }, '\n'))
  assert(vim.wait(2000, function() return #received >= 8 end), vim.inspect(errors))
  local expected = {
    { 'hover', { tab = 2, url = vim.NIL } }, { 'tab', { id = 3 } }, { 'ready' },
    { 'rename', { { from = '/src', to = '/new file' } } },
    { 'rename', { { from = '/b', to = '/c' }, { from = '/c', to = '/d' } } },
    { 'rename', { { from = '/a', to = '/b' } } },
    { 'delete', { { from = '/a' }, { from = '/b' } } },
  }
  if quick then expected[#expected + 1] = { 'nvim-quick-open', { url = '/target' } } end
  expected[#expected + 1] = { 'delete', { { from = '/z' } } }
  expect(expected)

  local done = false
  local function finish()
    events.close(s)
    received[#received + 1] = 'done'
    done = true
  end
  s.on_event = function(_, body)
    received[#received + 1] = body.id
    if body.id == 4 then
      append('tab' .. addr .. '{"id":6}\ntab' .. addr .. '{"id":7}')
      events.stop(s, finish)
      vim.async.sleep(5)
      received[#received + 1] = 'returned'
    end
  end
  append('tab' .. addr .. '{"id":4}\ntab' .. addr .. '{"id":5}\n')
  assert(vim.wait(2000, function() return done end))
  expect({ 4, 'returned', 5, 6, 'done' })
  events.close(s)
  assert(uv.fs_unlink(file))
  assert(uv.fs_rmdir(dir))
end

run(false)
run(true)
