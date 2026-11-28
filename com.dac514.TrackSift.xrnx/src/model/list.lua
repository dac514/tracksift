--[[
  State of a scrollable, filterable list (the Songs and Samples columns).
  Pure Lua: the UI only renders `visible()` and forwards keys and clicks.

  Filtering is type-ahead: every space-separated word of the query must occur
  (case-insensitively) in the item's `search` text (or its `text`).
]]

local M = {}

---@class ListItem
---@field text string shown in the row
---@field search string? matched against the query (defaults to text)
---@field key any stable identity, used to keep the selection across filters
---@field [string] any callers attach their own data

---@class ListRow
---@field row integer 1-based row on screen
---@field index integer position in the filtered list
---@field item ListItem
---@field selected boolean

---@class ListState
---@field items ListItem[]
---@field view integer[] indices into `items` that pass the filter
---@field query string
---@field selected integer index into `view` (0 = none)
---@field top integer first visible index into `view`
---@field rows integer number of visible rows
local List = {}
List.__index = List

---@param rows integer
---@return ListState
function M.new(rows)
  return setmetatable(
    { items = {}, view = {}, query = "", selected = 0, top = 1, rows = rows },
    List
  )
end

---@param query string
---@return string[]
local function words(query)
  local out = {}
  for w in query:lower():gmatch "%S+" do
    out[#out + 1] = w
  end
  return out
end

---@param item ListItem
---@param ws string[]
---@return boolean
local function matches(item, ws)
  if #ws == 0 then
    return true
  end
  local hay = (item.search or item.text):lower()
  for _, w in ipairs(ws) do
    if not hay:find(w, 1, true) then
      return false
    end
  end
  return true
end

---Rebuild the filtered view, keeping the selected item when it still passes.
function List:refilter()
  local keep = self:selected_item()
  local ws = words(self.query)
  local view = {}
  for i, item in ipairs(self.items) do
    if matches(item, ws) then
      view[#view + 1] = i
    end
  end
  self.view = view
  self.selected = #view > 0 and 1 or 0
  if keep then
    for vi, ii in ipairs(view) do
      if self.items[ii].key == keep.key then
        self.selected = vi
        break
      end
    end
  end
  self.top = 1
  self:reveal()
end

---Replace the items (selection is kept by key when possible).
---@param items ListItem[]
function List:set_items(items)
  self.items = items
  self:refilter()
end

---@param query string
function List:set_query(query)
  self.query = query
  self:refilter()
end

---@return integer
function List:count()
  return #self.view
end

---@param index integer index into the filtered view
---@return ListItem|nil
function List:get(index)
  local ii = self.view[index]
  return ii and self.items[ii] or nil
end

---@return ListItem|nil
function List:selected_item()
  return self:get(self.selected)
end

---@return integer
function List:max_top()
  return math.max(1, #self.view - self.rows + 1)
end

---Scroll so the selection is visible.
function List:reveal()
  if self.selected > 0 then
    if self.selected < self.top then
      self.top = self.selected
    elseif self.selected > self.top + self.rows - 1 then
      self.top = self.selected - self.rows + 1
    end
  end
  self.top = math.max(1, math.min(self.top, self:max_top()))
end

---@param index integer
---@return boolean changed
function List:select(index)
  local n = #self.view
  if n == 0 then
    self.selected = 0
    return false
  end
  index = math.max(1, math.min(index, n))
  local changed = index ~= self.selected
  self.selected = index
  self:reveal()
  return changed
end

---@param delta integer
---@return boolean changed
function List:move(delta)
  if self.selected == 0 then
    return self:select(1)
  end
  return self:select(self.selected + delta)
end

---@param direction integer 1 or -1
---@return boolean changed
function List:page(direction)
  return self:move(direction * math.max(1, self.rows - 1))
end

---@param top integer
function List:scroll_to(top)
  self.top = math.max(1, math.min(math.floor(top), self:max_top()))
end

---@return ListRow[]
function List:visible()
  local out = {}
  for r = 1, self.rows do
    local index = self.top + r - 1
    local item = self:get(index)
    if item then
      out[#out + 1] = { row = r, index = index, item = item, selected = index == self.selected }
    end
  end
  return out
end

return M
