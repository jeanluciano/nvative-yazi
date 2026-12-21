local modes = { 'cwd', 'toggle', 'quick' }
vim.api.nvim_create_user_command('Yazi', function(opts)
  local mode = opts.fargs[1]
  if mode and not vim.list_contains(modes, mode) then error('Usage: Yazi [cwd|toggle|quick]') end
  require('yazi').open(mode)
end, {
  nargs = '?',
  complete = function(prefix)
    return vim.tbl_filter(function(mode) return vim.startswith(mode, prefix) end, modes)
  end,
})
