local api = vim.api
local path = require('yazi.path')
local M = {}

local function restyled(value, restore)
  local parts = {}
  local owned = { Normal = true, NormalNC = true }
  for part in value:gmatch('[^,]+') do
    local name = part:match('^([^:]+):')
    if not owned[name] or (restore and part ~= name .. ':YaziHover') then
      parts[#parts + 1] = part
      if name then owned[name] = nil end
    end
  end
  if restore then
    for part in restore:gmatch('[^,]+') do
      if owned[part:match('^([^:]+):')] then parts[#parts + 1] = part end
    end
  else
    parts[#parts + 1] = 'Normal:YaziHover'
    parts[#parts + 1] = 'NormalNC:YaziHover'
  end
  return table.concat(parts, ',')
end

function M.refresh(s, clear)
  local tab = s.tabs[s.tab]
  local hover = not clear and tab and tab.hover
  local matches = {}
  if hover and api.nvim_tabpage_is_valid(s.origin_tab) then
    for _, win in ipairs(api.nvim_tabpage_list_wins(s.origin_tab)) do
      if path.ordinary(win) and api.nvim_buf_get_name(api.nvim_win_get_buf(win)) == hover then
        matches[win] = true
        if not s.highlights[win] then
          -- Do not set the window default: new buffers would inherit the overlay.
          local old = vim.wo[win][0].winhighlight
          local new = restyled(old)
          vim.wo[win][0].winhighlight = new
          s.highlights[win] = { old = old, new = new }
        end
      end
    end
  end
  for win, saved in pairs(s.highlights) do
    if not matches[win] then
      if api.nvim_win_is_valid(win) then
        local opts = vim.wo[win][0]
        local now = opts.winhighlight
        if now == saved.new then
          opts.winhighlight = saved.old
        elseif now:find(':YaziHover', 1, true) then
          opts.winhighlight = restyled(now, saved.old)
        end
      end
      s.highlights[win] = nil
    end
  end
end

function M.update(s, kind, body)
  local id = kind == 'tab' and body.id or body.tab
  if type(id) ~= 'number' and type(id) ~= 'string' then return end
  local tab = s.tabs[id] or {}
  s.tabs[id] = tab
  if kind == 'tab' then
    s.tab, s.explicit = id, true
  elseif kind == 'cd' then
    local cwd = path.local_path(body.url)
    if not cwd then return end
    if not s.explicit and not tab.cwd then s.tab = id end
    if tab.cwd ~= cwd then tab.hover, tab.last = nil, nil end
    tab.cwd = cwd
  elseif kind == 'hover' then
    s.tab = s.tab or id
    tab.hover = path.local_path(body.url)
    tab.last = tab.hover or tab.last
  end
  if s.tab == id then M.refresh(s) end
end

function M.rewrite(s, rewrite)
  for _, tab in pairs(s.tabs) do
    for _, key in ipairs({ 'cwd', 'hover', 'last' }) do
      if tab[key] then tab[key] = rewrite(tab[key]) end
    end
  end
  local visible, seen = {}, {}
  for _, file in ipairs(s.visible) do
    local new = rewrite(file)
    if new and not seen[new] then
      visible[#visible + 1] = new
      seen[new] = true
    end
  end
  s.visible = visible
  M.refresh(s)
end

return M
