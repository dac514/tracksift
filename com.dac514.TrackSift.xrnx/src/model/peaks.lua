--[[
  Waveform overview: min/max per screen column. Pure Lua.
  Long samples are sampled with a stride, so the cost stays small.
]]

local M = {}

local MAX_READS_PER_COLUMN = 48

---@class Peaks
---@field min number[] per column, -1..1
---@field max number[] per column, -1..1
---@field columns integer

---Peaks from any frame reader.
---@param frames integer
---@param channels integer
---@param columns integer
---@param read fun(channel: integer, frame: integer): number value -1..1, frames 1-based
---@return Peaks
function M.from_reader(frames, channels, columns, read)
  local mins, maxs = {}, {}
  columns = math.max(1, columns)
  for c = 1, columns do
    local first = math.floor((c - 1) * frames / columns) + 1
    local last = math.max(first, math.floor(c * frames / columns))
    local step = math.max(1, math.floor((last - first + 1) / MAX_READS_PER_COLUMN))
    local lo, hi = 1, -1
    if first <= frames then
      for f = first, math.min(last, frames), step do
        for ch = 1, channels do
          local v = read(ch, f)
          if v < lo then
            lo = v
          end
          if v > hi then
            hi = v
          end
        end
      end
    end
    if hi < lo then
      lo, hi = 0, 0
    end
    mins[c], maxs[c] = lo, hi
  end
  return { min = mins, max = maxs, columns = columns }
end

---Peaks from s16le PCM (interleaved).
---@param pcm string
---@param channels integer
---@param columns integer
---@return Peaks
function M.from_s16(pcm, channels, columns)
  local byte = string.byte
  local frames = math.floor(#pcm / (2 * channels))
  return M.from_reader(frames, channels, columns, function(ch, f)
    local at = ((f - 1) * channels + (ch - 1)) * 2 + 1
    local lo, hi = byte(pcm, at, at + 1)
    local v = lo + hi * 256
    if v >= 32768 then
      v = v - 65536
    end
    return v / 32768
  end)
end

return M
