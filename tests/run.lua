local root = vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))
local ok, err = xpcall(function()
  assert(vim.fn.exists(':Yazi') == 2, 'Add the plugin to runtimepath before startup')
  for _, test in ipairs({ 'path', 'events', 'quick', 'view', 'actions', 'sync', 'lsp' }) do
    local dir = vim.fn.tempname()
    assert(vim.uv.fs_mkdir(dir, 448))
    vim.api.nvim_set_current_dir(dir)
    dofile(root .. '/' .. test .. '.lua')
  end
end, debug.traceback)
if not ok then
  print(err)
  vim.cmd('cquit 1')
end
print('nvative-yazi-ok')
vim.cmd('qa!')
