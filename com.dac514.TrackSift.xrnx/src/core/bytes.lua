--[[
  Byte access for format readers. Pure Lua (no renoise.*).

  * A ByteSource is anything with `:size()` and `:read(offset, length)` using
    0-based offsets. `read` may return fewer bytes at the end of the data.
  * The little-endian helpers (`u8`, `u16`, `u32`, ...) read from a plain string at
    a 0-based offset and return 0 past the end, so truncated files degrade
    instead of crashing; readers check sizes where it matters.
]]

local M = {}

---@class ByteSource
---@field size fun(self: ByteSource): integer
---@field read fun(self: ByteSource, offset: integer, length: integer): string

---@param s string
---@return ByteSource
function M.string_source(s)
  return {
    size = function()
      return #s
    end,
    read = function(_, offset, length)
      return s:sub(offset + 1, offset + length)
    end,
  }
end

---A source over an open file handle (opened "rb"). Reads seek every time, so the
---handle can be shared by sequential readers.
---@param handle file*
---@return ByteSource
function M.file_source(handle)
  local size = handle:seek "end"
  return {
    size = function()
      return size
    end,
    read = function(_, offset, length)
      if length <= 0 or offset >= size then
        return ""
      end
      handle:seek("set", offset)
      return handle:read(length) or ""
    end,
  }
end

---A window `[offset, offset + length)` of another source (for containers).
---@param src ByteSource
---@param offset integer
---@param length integer
---@return ByteSource
function M.slice(src, offset, length)
  local max = math.max(0, math.min(length, src:size() - offset))
  return {
    size = function()
      return max
    end,
    read = function(_, off, len)
      if off >= max then
        return ""
      end
      return src:read(offset + off, math.min(len, max - off))
    end,
  }
end

---Read a whole source into a string.
---@param src ByteSource
---@return string
function M.all(src)
  return src:read(0, src:size())
end

local byte = string.byte

---@param s string
---@param p integer 0-based offset
---@return integer
function M.u8(s, p)
  return byte(s, p + 1) or 0
end

---@param s string
---@param p integer
---@return integer
function M.s8(s, p)
  local v = byte(s, p + 1) or 0
  return v >= 128 and v - 256 or v
end

---@param s string
---@param p integer
---@return integer
function M.u16(s, p)
  local a, b = byte(s, p + 1, p + 2)
  return (a or 0) + (b or 0) * 256
end

---@param s string
---@param p integer
---@return integer
function M.s16(s, p)
  local v = M.u16(s, p)
  return v >= 32768 and v - 65536 or v
end

---@param s string
---@param p integer
---@return integer
function M.u16be(s, p)
  local a, b = byte(s, p + 1, p + 2)
  return (a or 0) * 256 + (b or 0)
end

---@param s string
---@param p integer
---@return integer
function M.u32(s, p)
  local a, b, c, d = byte(s, p + 1, p + 4)
  return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216
end

---@param s string
---@param p integer
---@return integer
function M.s32(s, p)
  local v = M.u32(s, p)
  return v >= 2147483648 and v - 4294967296 or v
end

---A fixed-size text field: cut at the first NUL, trailing spaces removed.
---@param s string
---@param p integer
---@param len integer
---@return string
function M.text(s, p, len)
  local raw = s:sub(p + 1, p + len)
  local nul = raw:find("\0", 1, true)
  if nul then
    raw = raw:sub(1, nul - 1)
  end
  return (raw:gsub("[%s%z]+$", ""))
end

---@param s string
---@param p integer
---@param len integer
---@return string
function M.raw(s, p, len)
  return s:sub(p + 1, p + len)
end

---@param n integer
---@return string
function M.le16(n)
  n = n % 65536
  return string.char(n % 256, math.floor(n / 256))
end

---@param n integer
---@return string
function M.le32(n)
  n = n % 4294967296
  return string.char(
    n % 256,
    math.floor(n / 256) % 256,
    math.floor(n / 65536) % 256,
    math.floor(n / 16777216)
  )
end

return M
