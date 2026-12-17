--[[
  Raw tracker sample data -> 16-bit little-endian PCM (interleaved when stereo).
  Pure Lua. Every function takes and returns plain strings.
]]

local byte, char, concat = string.byte, string.char, table.concat
local unpack = unpack

local M = {}

local S8, U8 = {}, {}
for b = 0, 255 do
  S8[char(b)] = "\0" .. char(b) -- signed byte is already the high byte
  U8[char(b)] = "\0" .. char((b + 128) % 256)
end

---Signed 8-bit -> s16le.
---@param s string
---@return string
function M.from_s8(s)
  return (s:gsub(".", S8))
end

---Unsigned 8-bit -> s16le.
---@param s string
---@return string
function M.from_u8(s)
  return (s:gsub(".", U8))
end

---Unsigned 16-bit little-endian -> s16le (flip the sign bit).
---@param s string
---@return string
function M.from_u16le(s)
  s = s:sub(1, #s - #s % 2)
  return (s:gsub("(.)(.)", function(lo, hi)
    return lo .. char((byte(hi) + 128) % 256)
  end))
end

---Signed 16-bit big-endian -> s16le.
---@param s string
---@return string
function M.from_s16be(s)
  s = s:sub(1, #s - #s % 2)
  return (s:gsub("(.)(.)", "%2%1"))
end

---Collects bytes and turns them into a string in chunks.
---@return fun(b: integer), fun(): string
local function builder()
  local buf, n, parts = {}, 0, {}
  local function put(b)
    n = n + 1
    buf[n] = b
    if n == 4096 then
      parts[#parts + 1] = char(unpack(buf, 1, n))
      n = 0
    end
  end
  local function finish()
    if n > 0 then
      parts[#parts + 1] = char(unpack(buf, 1, n))
      n = 0
    end
    return concat(parts)
  end
  return put, finish
end
M.builder = builder

---Delta-coded 8-bit (XM) -> plain signed 8-bit.
---@param s string
---@return string
function M.undelta8(s)
  local put, finish = builder()
  local acc = 0
  for i = 1, #s do
    acc = (acc + byte(s, i)) % 256
    put(acc)
  end
  return finish()
end

---Delta-coded 16-bit little-endian (XM) -> plain s16le.
---@param s string
---@return string
function M.undelta16(s)
  local put, finish = builder()
  local acc = 0
  for i = 1, #s - 1, 2 do
    local lo, hi = byte(s, i, i + 1)
    acc = (acc + lo + hi * 256) % 65536
    put(acc % 256)
    put(math.floor(acc / 256))
  end
  return finish()
end

---ModPlug 4-bit ADPCM (MOD, S3M, XM, IT written by ModPlug Tracker): 16 signed
---deltas, then two 4-bit table indices per byte, low nibble first, summed into a
---signed 8-bit value. Same as OpenMPT's SampleIO. Bytes past the end of `s`
---read as 0 (so truncated data still yields `frames` values).
---@param s string the table followed by the packed nibbles
---@param frames integer
---@return string signed 8-bit
function M.adpcm4(s, frames)
  local deltas = {}
  for i = 0, 15 do
    deltas[i] = byte(s, i + 1) or 0
  end
  local put, finish = builder()
  local acc = 0
  for i = 0, frames - 1 do
    local b = byte(s, 17 + math.floor(i / 2)) or 0
    local nibble = (i % 2 == 0) and (b % 16) or math.floor(b / 16)
    acc = (acc + deltas[nibble]) % 256
    put(acc)
  end
  return finish()
end

---Two s16le mono strings of equal length -> one interleaved stereo string.
---@param left string
---@param right string
---@return string
function M.interleave(left, right)
  local put, finish = builder()
  local n = math.min(#left, #right)
  for i = 1, n - 1, 2 do
    local a, b = byte(left, i, i + 1)
    local c, d = byte(right, i, i + 1)
    put(a)
    put(b)
    put(c)
    put(d)
  end
  return finish()
end

return M
