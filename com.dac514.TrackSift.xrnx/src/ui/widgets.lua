--[[
  Reusable ViewBuilder pieces for TrackSift's dialog: layout constants, titled
  sections, a flat clickable list (rows of text, a highlight and a scroll bar),
  the waveform canvas and the logo mark.
]]

local labels = require "src.labels"

local M = {}

-- Layout grid. Everything is a multiple of these so edges line up.
M.MARGIN = 12 -- dialog margin
M.GAP = 12 -- between sections
M.INNER = 10 -- inside a section
M.SPACING = 4 -- between controls
M.ROW_H = 20 -- list row height
M.BUTTON_H = 26
M.SCROLL_W = 14
-- Renoise text views grow to fit their text, so long names would push panels
-- off the grid. Lists cut text to a character budget from these widths
-- (bold, the selected row's font, is the widest).
M.CHAR_W = 7.4

---Characters that fit in `px` pixels.
---@param px integer
---@return integer
function M.chars(px)
  return math.max(4, math.floor(px / M.CHAR_W))
end

---A titled panel.
---@param vb renoise.ViewBuilder
---@param title string
---@param width integer
---@param children renoise.Views.View[]
---@param id string?
---@return renoise.Views.View
function M.section(vb, title, width, children, id)
  local col = vb:column {
    id = id,
    background = "group",
    margin = M.INNER,
    spacing = M.SPACING,
    width = width,
    vb:text { id = id and (id .. "_title") or nil, text = title, font = "bold", style = "strong" },
    vb:space { width = width - 2 * M.INNER, height = 2 }, -- pins the section to the grid
  }
  for _, child in ipairs(children) do
    col:add_view(child)
  end
  return col
end

---Muted helper text.
---@param vb renoise.ViewBuilder
---@param text string
---@param width integer?
---@param id string?
---@return renoise.Views.Text
function M.hint(vb, text, width, id)
  return vb:text { id = id, text = text, style = "disabled", width = width }
end

---@class ListWidget
---@field view renoise.Views.View
---@field render fun(state: ListState, focused: boolean, empty_text: string?)

---A flat list: one rack per row (its background is the highlight), text inside.
---Clicks are mapped to rows through the mouse handler's hover views.
---@param vb renoise.ViewBuilder
---@param id string unique prefix
---@param rows integer
---@param width integer total width including the scroll bar
---@param handlers { click: fun(index: integer, double: boolean), scroll: fun(top: integer), wheel: fun(delta: integer) }
---@param split integer? width of the main text when rows also show a muted `detail`
---@return ListWidget
function M.list(vb, id, rows, width, handlers, split)
  local text_w = width - M.SCROLL_W - M.SPACING - 2
  local main_w = split or (text_w - 14)
  local detail_w = math.max(1, text_w - 14 - main_w)
  local column = vb:column {
    id = id .. "_rows",
    background = "border",
    width = text_w,
    margin = 1,
    mouse_events = { "down", "double", "wheel" },
    mouse_handler = function(event)
      if event.type == "wheel" then
        handlers.wheel((event.direction == "up") and -3 or 3)
        return nil
      end
      for _, hv in ipairs(event.hover_views or {}) do
        local r = tonumber((hv.id or ""):match("^" .. id .. "_row(%d+)$"))
        if r then
          handlers.click(r, event.type == "double")
          return nil
        end
      end
      return nil
    end,
  }
  local row_views, text_views, detail_views = {}, {}, {}
  for r = 1, rows do
    local t = vb:text { id = id .. "_text" .. r, width = main_w, height = M.ROW_H, text = "" }
    local d = vb:text {
      id = id .. "_detail" .. r,
      width = detail_w,
      height = M.ROW_H,
      text = "",
      style = "disabled",
    }
    local row = vb:row {
      id = id .. "_row" .. r,
      width = text_w - 2,
      height = M.ROW_H,
      vb:space { width = 7 },
      t,
      d,
    }
    d.visible = split ~= nil
    row_views[r], text_views[r], detail_views[r] = row, t, d
    column:add_view(row)
  end
  local scroll = vb:scrollbar {
    id = id .. "_scroll",
    width = M.SCROLL_W,
    height = rows * M.ROW_H + 2,
    min = 1,
    max = rows + 1, -- the page step must fit in the range
    value = 1,
    pagestep = rows,
    autohide = false,
    notifier = function(v)
      handlers.scroll(v)
    end,
  }
  local view = vb:row { spacing = M.SPACING, column, scroll }
  local main_chars, detail_chars = M.chars(main_w), M.chars(detail_w)
  local full_chars = M.chars(main_w + detail_w)

  local function render(state, focused, empty_text)
    local visible = state:visible()
    for r = 1, rows do
      local entry = visible[r]
      local row, t, d = row_views[r], text_views[r], detail_views[r]
      local detail = entry and entry.item.detail or ""
      d.text = labels.middle(detail, detail_chars)
      -- No folder to show: the name may use the whole row.
      local wide = split ~= nil and detail == ""
      d.visible = split ~= nil and not wide
      t.width = wide and (main_w + detail_w) or main_w
      if entry then
        t.text = labels.middle(entry.item.text, wide and full_chars or main_chars)
        if entry.selected then
          row.background = focused and "panel" or "body"
          t.style = "strong"
          t.font = "bold"
        else
          row.background = "invisible"
          t.style = "normal"
          t.font = "normal"
        end
      else
        row.background = "invisible"
        t.font = "normal"
        if r == 1 and #visible == 0 and empty_text then
          t.text = empty_text
          t.style = "disabled"
        else
          t.text = ""
          t.style = "normal"
        end
      end
    end
    -- The scroll bar covers [1, count + 1) with a page of `rows`.
    local count = state:count()
    local max = math.max(rows, count) + 1
    if scroll.max ~= max then
      scroll.max = max
    end
    scroll.pagestep = rows
    if scroll.value ~= state.top then
      scroll.value = state.top
    end
    scroll.active = count > rows
  end

  return { view = view, render = render }
end

---Draw a waveform overview with an optional loop region.
---@param ctx renoise.Views.Canvas.Context
---@param w integer
---@param h integer
---@param peaks Peaks|nil
---@param loop { start: number, finish: number }|nil fractions 0..1
---@param message string|nil shown instead (centred dots) when there is nothing to draw
function M.draw_wave(ctx, w, h, peaks, loop, message)
  ctx:clear_rect(0, 0, w, h)
  ctx.fill_color = "main_back"
  ctx:begin_path()
  ctx:rect(0, 0, w, h)
  ctx:fill()
  local mid = h / 2
  -- centre line
  ctx.stroke_color = "button_back"
  ctx.line_width = 1
  ctx:begin_path()
  ctx:move_to(0, mid + 0.5)
  ctx:line_to(w, mid + 0.5)
  ctx:stroke()
  if loop and peaks then
    ctx.global_alpha = 56 -- 0..255 (not 0..1)
    ctx.fill_color = "selected_button_back"
    ctx:begin_path()
    ctx:rect(loop.start * w, 0, math.max(1, (loop.finish - loop.start) * w), h)
    ctx:fill()
    ctx.global_alpha = 255
  end
  if not peaks then
    -- three quiet dots: "nothing here yet"
    ctx.fill_color = "button_back"
    for i = -1, 1 do
      ctx:begin_path()
      ctx:arc(w / 2 + i * 12, mid, 2.5, 0, math.pi * 2, false)
      ctx:fill()
    end
    return
  end
  ctx.fill_color = "selected_button_back"
  ctx:begin_path()
  local scale = (h / 2) - 4
  for c = 1, peaks.columns do
    local x = (c - 1) * w / peaks.columns
    ctx:move_to(x, mid - peaks.max[c] * scale)
    ctx:line_to(x, mid - peaks.min[c] * scale + 1)
  end
  ctx.stroke_color = "selected_button_back"
  ctx.line_width = math.max(1, w / peaks.columns)
  ctx:stroke()
end

---The TrackSift mark: grains falling through a sieve, sorted by size.
---@param ctx renoise.Views.Canvas.Context
---@param w integer
---@param h integer
function M.draw_logo(ctx, w, h)
  ctx:clear_rect(0, 0, w, h)
  -- the sieve: a shallow bowl
  ctx.stroke_color = "body_font"
  ctx.line_width = 2
  ctx:begin_path()
  ctx:move_to(2, 7)
  ctx:quadratic_curve_to(w / 2, 17, w - 2, 7)
  ctx:stroke()
  -- the mesh
  ctx.line_width = 1
  ctx:set_line_dash { 2, 2 }
  ctx:begin_path()
  ctx:move_to(5, 9)
  ctx:line_to(w - 5, 9)
  ctx:stroke()
  ctx:set_line_dash {}
  -- the grains that made it through: one big, two small
  ctx.fill_color = "selected_button_back"
  local grains = { { w / 2, h - 5, 2.6 }, { w / 2 - 6, h - 9, 1.6 }, { w / 2 + 6, h - 10, 1.4 } }
  for _, g in ipairs(grains) do
    ctx:begin_path()
    ctx:arc(g[1], g[2], g[3], 0, math.pi * 2, false)
    ctx:fill()
  end
end

return M
