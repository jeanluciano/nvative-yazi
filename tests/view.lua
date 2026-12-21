local api = vim.api
local view, actions = require('yazi.view'), require('yazi.actions')
local a, b = vim.fn.getcwd()..'/view a', vim.fn.getcwd()..'/view b'
vim.fn.writefile({'hello'}, a)
vim.fn.writefile({'world'}, b)
actions.open_file('edit', a)
local origin = api.nvim_get_current_win()
local original = 'Normal:ErrorMsg,LineNr:Comment'
vim.wo[origin].winhighlight = original
vim.cmd.split()
local clone = api.nvim_get_current_win()
actions.open_file('vsplit',b)
local other = api.nvim_get_current_win()
local s = { tabs={}, highlights={}, origin=origin, origin_tab=api.nvim_get_current_tabpage() }
api.nvim_win_set_cursor(origin,{1,2})
local function marked(win) return vim.wo[win].winhighlight:find('Normal:YaziHover',1,true) end
view.update(s,'cd',{tab=2,url=vim.fn.getcwd()})
view.update(s,'cd',{tab=1,url=vim.fn.getcwd()})
view.update(s,'hover',{tab=1,url=a})
view.update(s,'hover',{tab=2,url=b})
assert(marked(origin) and marked(clone) and not marked(other))
assert(api.nvim_get_current_win()==other and api.nvim_win_get_cursor(origin)[2]==2)
view.update(s,'tab',{id=2})
assert(not marked(origin) and marked(other) and vim.wo[origin].winhighlight==original)
view.update(s,'hover',{tab=2,url=vim.NIL})
assert(not marked(other) and s.tabs[2].last==b)
view.update(s,'tab',{id=1})
vim.wo[clone].winhighlight = vim.wo[clone].winhighlight .. ',CursorLine:Visual'
view.refresh(s,true)
assert(vim.wo[clone].winhighlight:match('CursorLine:Visual') and not marked(clone))
view.update(s,'tab',{id=2})
view.update(s,'hover',{tab=2,url=b})
view.refresh(s,true)
local transient = api.nvim_create_buf(true,false)
api.nvim_win_set_buf(other,transient)
assert(not marked(other))
api.nvim_win_set_buf(other,vim.fn.bufnr(b))
actions.quick_open(s,b)
assert(api.nvim_win_get_buf(origin)~=api.nvim_win_get_buf(other))
s.quick=true
local buf = api.nvim_win_get_buf(origin)
api.nvim_buf_set_lines(buf,0,1,false,{'unsaved'})
actions.quick_open(s,b)
assert(api.nvim_get_current_win()==other and api.nvim_win_get_buf(origin)==api.nvim_win_get_buf(other))
assert(vim.bo[buf].modified and api.nvim_buf_get_lines(buf,0,1,false)[1]=='unsaved')
api.nvim_win_close(origin,false)
actions.quick_open(s,a)
assert(api.nvim_buf_get_name(0)==b)
vim.cmd.only()
vim.cmd.enew()
local save = vim.env.PATH
vim.env.PATH = '/no-such-directory'
require('yazi').open()
vim.env.PATH = save
assert(#api.nvim_list_wins()==1 and api.nvim_get_current_win()==other)

local split = api.nvim_get_current_win()
vim.cmd.vsplit()
local origin_win = api.nvim_get_current_win()
for _, command in ipairs({ 'Yazi quick', 'Yazi' }) do
  api.nvim_set_current_win(origin_win)
  vim.cmd(command)
  local picker, term = api.nvim_get_current_win(), api.nvim_get_current_buf()
  assert(picker ~= origin_win and vim.bo[term].buftype == 'terminal')
  vim.cmd.stopinsert()
  api.nvim_set_current_win(split)
  assert(vim.wait(2500, function() return not api.nvim_buf_is_valid(term) end), 'Yazi did not close on focus loss')
  assert(not api.nvim_win_is_valid(picker) and api.nvim_get_current_win() == split)
  assert(#api.nvim_list_wins() == 2)
end
vim.cmd.only()

-- A startup dashboard is an unlisted nofile buffer in a regular window.
local dashboard = api.nvim_create_buf(false, true)
vim.bo[dashboard].bufhidden = 'wipe'
vim.bo[dashboard].modifiable = false
api.nvim_set_current_buf(dashboard)
local main = api.nvim_get_current_win()
local picker = api.nvim_open_win(api.nvim_create_buf(false, true), true, {
  relative = 'editor', row = 0, col = 0, width = 30, height = 5,
})
actions.quick_open({ quick = true, origin = main }, a)
assert(api.nvim_buf_get_name(api.nvim_win_get_buf(main)) == a)
assert(api.nvim_get_current_win() == picker and not api.nvim_buf_is_valid(dashboard))
api.nvim_win_close(picker, true)
