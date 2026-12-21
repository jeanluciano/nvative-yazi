local api, uv = vim.api, vim.uv
local sync = require('yazi.sync')
local function apply(kind, items)
  return vim.async.run(sync.apply, kind, items):wait(2000)
end
local root = vim.fn.getcwd() .. '/lsp space'
vim.fn.mkdir(root)
local old, new, use = root..'/old.lua', root..'/new.lua', root..'/use.lua'
vim.fn.writefile({'return 1'},old)
vim.fn.writefile({'require("old")'},use)
require('yazi.actions').open_file('edit',old)
local buf = api.nvim_get_current_buf()
local seen, response = {}, nil
local filters = { filters = {{scheme='file',pattern={glob='**/*.lua',matches='file',options={ignoreCase=true}}}} }
local function cmd(dispatch)
  local count, closed = 0, false
  local function record(method, params)
    seen[method] = seen[method] or {}
    table.insert(seen[method],params)
  end
  return {
    request = function(method, params, cb)
      count = count + 1
      if method == 'initialize' then
        cb(nil, {capabilities={textDocumentSync={openClose=true,change=1},workspace={fileOperations={
          willRename=filters, didRename=filters, willDelete=filters, didDelete=filters,
        }}}})
      elseif method == 'shutdown' then cb(nil,nil)
      elseif method:match('^workspace/will') then
        record(method,params)
        if type(response) == 'function' then
          response(cb)
        else
          local result = response
          vim.schedule(function() cb(nil,result) end)
        end
      end
      return true,count
    end,
    notify = function(method, params)
      if method == 'exit' then closed=true; dispatch.on_exit(0,0)
      else record(method,params) end
      return true
    end,
    is_closing = function() return closed end,
    terminate = function() closed=true; dispatch.on_exit(0,0) end,
  }
end
local id = assert(vim.lsp.start({name='yazi-test',root_dir=root,cmd=cmd}))
assert(vim.wait(1000,function() return seen['textDocument/didOpen'] end))
local use_uri = vim.uri_from_fname(use)
local edits = {{range={start={line=0,character=9},['end']={line=0,character=12}},newText='new'}}
response = {changes={[use_uri]=edits}}
local function rename(from,to)
  assert(uv.fs_rename(from,to))
  apply('rename',{{from=from,to=to}})
end
rename(old,new)
local function check(method, expected)
  local values = seen['workspace/'..method..'Files']
  assert(values and #values==1 and vim.deep_equal(values[1].files,{expected}), method..': '..vim.inspect(values))
end
local pair = {oldUri=vim.uri_from_fname(old),newUri=vim.uri_from_fname(new)}
check('willRename',pair)
check('didRename',pair)
assert(vim.lsp.buf_is_attached(buf,id) and api.nvim_buf_get_name(buf)==new)
local opened, closed = seen['textDocument/didOpen'],seen['textDocument/didClose']
assert(#opened==2 and #closed==1 and closed[1].textDocument.uri==pair.oldUri and opened[2].textDocument.uri==pair.newUri)
local ref = vim.fn.bufnr(use)
assert(ref > 0 and vim.bo[ref].modified and api.nvim_buf_get_lines(ref,0,1,false)[1]=='require("new")')
assert(vim.fn.readfile(use)[1]=='require("old")')
for _, file in ipairs({root..'/skip.txt',vim.fn.getcwd()..'/outside.lua'}) do
  vim.fn.writefile({},file)
  rename(file,file..'.other'..file:sub(-4))
end
check('willRename',pair)
local bad = {{range={start={line=0,character=0},['end']={line=0,character=1}},newText='!'}}
response = {documentChanges={{textDocument={uri=use_uri,version=-9},edits=bad}}}
rename(new,old)
assert(api.nvim_buf_get_lines(ref,0,1,false)[1]=='require("new")')
response = {documentChanges={{textDocument={uri=use_uri},edits=bad},{kind='delete',uri=use_uri}}}
rename(old,new)
assert(uv.fs_stat(use) and api.nvim_buf_get_lines(ref,0,1,false)[1]=='require("new")')
local late
response = function(cb) late = cb end
rename(new,old)
assert(api.nvim_buf_get_name(buf)==old and #seen['workspace/didRenameFiles']==4)
assert(#seen['$/cancelRequest']==1)
assert(not vim.fn.execute('messages'):find('E211:',1,true))
assert(#api.nvim_get_autocmds({event='FileChangedShell',buffer=buf}) == 0)
late(nil, {changes={[use_uri]=bad}})
assert(api.nvim_buf_get_lines(ref,0,1,false)[1]=='require("new")')

-- The first client can't finish until the second has been queried. Reply
-- in reverse order; only the first client's edit should be applied.
local other = assert(vim.lsp.start({name='yazi-other',root_dir=root,cmd=cmd}))
assert(vim.wait(1000,function() return vim.lsp.buf_is_attached(buf,other) end))
local first
response = function(cb)
  if not first then first = cb; return end
  cb(nil, {changes={[use_uri]=bad}})
  first(nil, {changes={[use_uri]={{range=edits[1].range,newText='ref'}}}})
end
rename(old,new)
assert(api.nvim_buf_get_lines(ref,0,1,false)[1]=='require("ref")')
vim.lsp.get_client_by_id(other):stop(true)
assert(vim.wait(1000,function() return vim.lsp.get_client_by_id(other) == nil end))
response = function(cb)
  api.nvim_buf_set_lines(ref,0,1,false,{'user edit'})
  cb(nil,{changes={[use_uri]=bad}})
end
rename(new,old)
assert(api.nvim_buf_get_lines(ref,0,1,false)[1]=='user edit')
response = vim.NIL
assert(uv.fs_unlink(old))
apply('delete',{{from=old}})
check('willDelete',{uri=pair.oldUri})
check('didDelete',{uri=pair.oldUri})
assert(not api.nvim_buf_is_valid(buf))
vim.lsp.get_client_by_id(id):stop(true)
vim.cmd.enew()
