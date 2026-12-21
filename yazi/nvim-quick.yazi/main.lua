--- @sync entry
return {
  entry = function()
    local h = cx.active.current.hovered
    if not h then return end
    if h.cha.is_dir then
      ya.emit('enter', {})
    else
      ps.pub('nvim-quick-open', { url = tostring(h.url) })
    end
  end,
}
