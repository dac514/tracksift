--[[
  Text clean-up for names read from songs. Pure Lua.

  Tracker names are raw bytes, usually DOS code page 437, and often full of
  ASCII art. `to_utf8` keeps valid UTF-8 as is and maps anything else from
  CP437. `file_name` makes a safe, readable file or folder name on every OS.
]]

local M = {}

-- CP437 bytes 128..255 as UTF-8.
local CP437 = {}
do
  local chars = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐"
    .. "└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■ "
  local i = 128
  for ch in chars:gmatch "[%z\1-\127\194-\244][\128-\191]*" do
    CP437[i] = ch
    i = i + 1
  end
  assert(i == 256, "CP437 table must have 128 entries")
end

---@param s string
---@return boolean
function M.is_utf8(s)
  local i, n = 1, #s
  while i <= n do
    local c = s:byte(i)
    local len
    if c < 0x80 then
      len = 1
    elseif c >= 0xC2 and c <= 0xDF then
      len = 2
    elseif c >= 0xE0 and c <= 0xEF then
      len = 3
    elseif c >= 0xF0 and c <= 0xF4 then
      len = 4
    else
      return false
    end
    for k = 1, len - 1 do
      local cc = s:byte(i + k)
      if not cc or cc < 0x80 or cc > 0xBF then
        return false
      end
    end
    i = i + len
  end
  return true
end

---Valid UTF-8 passes through; anything else is decoded as CP437.
---@param s string
---@return string
function M.to_utf8(s)
  if M.is_utf8(s) then
    return s
  end
  return (s:gsub("[\128-\255]", function(ch)
    return CP437[ch:byte()]
  end))
end

---Cut to at most `max` bytes without splitting a UTF-8 character.
---@param s string
---@param max integer
---@return string
function M.truncate(s, max)
  if #s <= max then
    return s
  end
  local cut = max
  -- step back over continuation bytes so the cut lands on a character start
  while cut > 0 and s:byte(cut + 1) and s:byte(cut + 1) >= 0x80 and s:byte(cut + 1) < 0xC0 do
    cut = cut - 1
  end
  return s:sub(1, cut)
end

---Name as shown to people: UTF-8, no control characters, single spaces.
---@param raw string|nil
---@return string
function M.display(raw)
  local s = M.to_utf8(raw or "")
  s = s:gsub("%c", " "):gsub("%s+", " ")
  return (s:gsub("^ ", ""):gsub(" $", ""))
end

local RESERVED = { CON = true, PRN = true, AUX = true, NUL = true }
for i = 1, 9 do
  RESERVED["COM" .. i] = true
  RESERVED["LPT" .. i] = true
end

---A file or folder name that is safe on Windows, macOS and Linux.
---Returns nil when nothing usable is left (the caller picks a fallback).
---@param raw string|nil
---@param max integer? maximum length in bytes (default 48)
---@return string|nil
function M.file_name(raw, max)
  local s = M.display(raw)
  s = s:gsub('[<>:"/\\|?*]', "_")
  -- box drawing, blocks and geometric shapes (ASCII art) become spaces
  s = s:gsub("\226[\148-\151][\128-\191]", " ")
  s = s:gsub("%s+", " ")
  local function trim(x)
    return (x:gsub("^[%s%.]+", ""):gsub("[%s%.]+$", ""))
  end
  s = trim(M.truncate(trim(s), max or 48))
  if s == "" or not s:find "[%w\128-\255]" then
    return nil
  end
  local base = (s:match "^[^.]*" or s):upper()
  if RESERVED[base] then
    s = "_" .. s
  end
  return s
end

---Zero-padded index: `pad(3, 99)` -> "03".
---@param i integer
---@param max integer largest index in the list
---@return string
function M.pad(i, max)
  local width = math.max(2, #tostring(max))
  return string.format("%0" .. width .. "d", i)
end

return M
