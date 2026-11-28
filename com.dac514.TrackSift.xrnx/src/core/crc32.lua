--[[
  CRC-32 (IEEE 802.3, the zip/PNG polynomial). Pure Lua with LuaJIT's `bit`.
]]

local bit = require "bit"
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local byte = string.byte

local M = {}

local TABLE = {}
for i = 0, 255 do
  local c = i
  for _ = 1, 8 do
    if band(c, 1) == 1 then
      c = bxor(rshift(c, 1), 0xEDB88320)
    else
      c = rshift(c, 1)
    end
  end
  TABLE[i] = c
end

---@param n integer signed or unsigned 32-bit
---@return integer unsigned
local function unsigned(n)
  if n < 0 then
    return n + 4294967296
  end
  return n
end

---Continue a running CRC with `s`. Start with `crc = 0`.
---@param crc integer
---@param s string
---@return integer
function M.update(crc, s)
  local c = bxor(crc, 0xFFFFFFFF)
  local n = #s
  local i = 1
  -- Unrolled by 8 for LuaJIT; byte() with ranges is cheap.
  while i + 7 <= n do
    local b1, b2, b3, b4, b5, b6, b7, b8 = byte(s, i, i + 7)
    c = bxor(TABLE[band(bxor(c, b1), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b2), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b3), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b4), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b5), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b6), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b7), 255)], rshift(c, 8))
    c = bxor(TABLE[band(bxor(c, b8), 255)], rshift(c, 8))
    i = i + 8
  end
  while i <= n do
    c = bxor(TABLE[band(bxor(c, byte(s, i)), 255)], rshift(c, 8))
    i = i + 1
  end
  return unsigned(bxor(c, 0xFFFFFFFF))
end

---@param s string
---@return integer
function M.of(s)
  return M.update(0, s)
end

return M
