--[[
  Impulse Tracker sample decompression (IT 2.14, and IT 2.15 with double
  delta). Pure Lua with LuaJIT's `bit`.

  The data is a series of blocks: a u16 byte count, then a bit stream (LSB
  first) that decodes up to 0x8000 (8-bit) or 0x4000 (16-bit) samples. Values
  use a variable bit width that the stream itself changes in three ways,
  depending on the current width.
]]

local bit = require "bit"
local band, bor, lshift, rshift, arshift = bit.band, bit.bor, bit.lshift, bit.rshift, bit.arshift
local byte = string.byte

local pcm = require "src.core.pcm"

local M = {}

---Decompress one channel.
---@param data string the whole file
---@param pos integer 0-based offset of the first block
---@param frames integer samples to produce
---@param is16 boolean
---@param it215 boolean double-delta (IT 2.15)
---@param yield fun()? called between blocks
---@return string samples s16le
---@return integer next_pos offset after the last block used
function M.decompress(data, pos, frames, is16, it215, yield)
  local put, finish = pcm.builder()
  local block_max = is16 and 0x4000 or 0x8000
  local top = is16 and 17 or 9
  local left = frames
  while left > 0 do
    local b1, b2 = byte(data, pos + 1, pos + 2)
    if not b2 then
      error("compressed sample data ends early", 0)
    end
    local clen = b1 + b2 * 256
    local bpos = pos + 3 -- 1-based index of the first stream byte
    local bend = bpos + clen -- one past the last stream byte
    pos = pos + 2 + clen
    local bitbuf, bitcnt = 0, 0
    local function bits(n)
      while bitcnt < n do
        local b = 0
        if bpos < bend then
          b = byte(data, bpos) or 0
        end
        bpos = bpos + 1
        bitbuf = bor(bitbuf, lshift(b, bitcnt))
        bitcnt = bitcnt + 8
      end
      local v = band(bitbuf, lshift(1, n) - 1)
      bitbuf = rshift(bitbuf, n)
      bitcnt = bitcnt - n
      return v
    end
    local count = math.min(block_max, left)
    local width = top
    local d1, d2 = 0, 0
    local done = 0
    while done < count do
      if width > top or width < 1 then
        error("corrupt compressed sample (bit width " .. width .. ")", 0)
      end
      local value = bits(width)
      local changed = false
      if width < 7 then
        if value == lshift(1, width - 1) then
          value = bits(is16 and 4 or 3) + 1
          width = (value < width) and value or value + 1
          changed = true
        end
      elseif width < top then
        local border = is16 and (rshift(0xFFFF, 17 - width) - 8) or (rshift(0xFF, 9 - width) - 4)
        local range = is16 and 16 or 8
        if value > border and value <= border + range then
          value = value - border
          width = (value < width) and value or value + 1
          changed = true
        end
      else
        if band(value, lshift(1, top - 1)) ~= 0 then
          width = band(value + 1, 0xFF)
          changed = true
        end
      end
      if not changed then
        local sample_bits = is16 and 16 or 8
        local v
        if width < sample_bits then
          local shift = 32 - width
          v = arshift(lshift(value, shift), shift)
        else
          local shift = 32 - sample_bits
          v = arshift(lshift(value, shift), shift)
        end
        if is16 then
          d1 = (d1 + v) % 65536
          d2 = (d2 + d1) % 65536
          local out = it215 and d2 or d1
          put(out % 256)
          put(rshift(out, 8))
        else
          d1 = (d1 + v) % 256
          d2 = (d2 + d1) % 256
          put(it215 and d2 or d1)
        end
        done = done + 1
      end
    end
    left = left - count
    if yield then
      yield()
    end
  end
  local out = finish()
  if not is16 then
    out = pcm.from_s8(out)
  end
  return out, pos
end

return M
