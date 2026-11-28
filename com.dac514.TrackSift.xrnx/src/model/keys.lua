--[[
  Dialog key events -> TrackSift actions. Pure Lua.
  Returning nil means "not ours": the dialog hands the key back to Renoise.
]]

local M = {}

---@class KeyAction
---@field type "move"|"page"|"edge"|"focus"|"add"|"preview"|"escape"|"erase"|"type"|"octave"
---@field delta integer?
---@field char string?

---@param key { name: string, modifiers: string?, character: string? }
---@return KeyAction|nil
function M.action(key)
  local mods = key.modifiers or ""
  local plain = mods == ""
  local name = key.name
  if name == "up" and mods == "shift" then
    return { type = "octave", delta = 1 }
  elseif name == "down" and mods == "shift" then
    return { type = "octave", delta = -1 }
  elseif name == "up" and plain then
    return { type = "move", delta = -1 }
  elseif name == "down" and plain then
    return { type = "move", delta = 1 }
  elseif name == "prior" and plain then
    return { type = "page", delta = -1 }
  elseif name == "next" and plain then
    return { type = "page", delta = 1 }
  elseif name == "home" and plain then
    return { type = "edge", delta = -1 }
  elseif name == "end" and plain then
    return { type = "edge", delta = 1 }
  elseif (name == "left" and plain) or (name == "tab" and mods == "shift") then
    return { type = "focus", delta = -1 }
  elseif (name == "right" or name == "tab") and plain then
    return { type = "focus", delta = 1 }
  elseif name == "return" and plain then
    return { type = "add" }
  elseif name == "space" and plain then
    return { type = "preview" }
  elseif name == "esc" and plain then
    return { type = "escape" }
  elseif name == "back" and plain then
    return { type = "erase" }
  end
  local ch = key.character
  if ch and #ch == 1 and (plain or mods == "shift") and ch:match "[%w%-%._#!&'()]" then
    return { type = "type", char = ch }
  end
  return nil
end

return M
