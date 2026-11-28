--[[
  Test-only builders for synthetic files: zip archives and tracker modules.
  Nothing here ships; nothing here comes from real songs.
]]

local bytes = require "src.core.bytes"
local crc32 = require "src.core.crc32"
local le16, le32 = bytes.le16, bytes.le32

local M = {}

---Fixed-width, NUL-padded text field.
---@param s string
---@param n integer
---@return string
function M.field(s, n)
  s = s:sub(1, n)
  return s .. string.rep("\0", n - #s)
end

---@class TestZipEntry
---@field name string
---@field data string? uncompressed contents (stored)
---@field deflated string? raw deflate stream (method 8); then `size` and `crc` are required
---@field size integer?
---@field crc integer?

---Build a zip archive.
---@param entries TestZipEntry[]
---@return string
function M.zip(entries)
  local body, central = {}, {}
  local offset = 0
  for _, e in ipairs(entries) do
    local method, payload, size, crc
    if e.deflated then
      method, payload, size, crc = 8, e.deflated, assert(e.size), assert(e.crc)
    else
      method, payload, size, crc = 0, e.data or "", #(e.data or ""), crc32.of(e.data or "")
    end
    local lh = "PK\3\4"
      .. le16(20)
      .. le16(0)
      .. le16(method)
      .. le16(0)
      .. le16(0)
      .. le32(crc)
      .. le32(#payload)
      .. le32(size)
      .. le16(#e.name)
      .. le16(0)
      .. e.name
    central[#central + 1] = "PK\1\2"
      .. le16(20)
      .. le16(20)
      .. le16(0)
      .. le16(method)
      .. le16(0)
      .. le16(0)
      .. le32(crc)
      .. le32(#payload)
      .. le32(size)
      .. le16(#e.name)
      .. le16(0)
      .. le16(0)
      .. le16(0)
      .. le16(0)
      .. le32(0)
      .. le32(offset)
      .. e.name
    body[#body + 1] = lh .. payload
    offset = offset + #lh + #payload
  end
  local cd = table.concat(central)
  return table.concat(body)
    .. cd
    .. "PK\5\6"
    .. le16(0)
    .. le16(0)
    .. le16(#entries)
    .. le16(#entries)
    .. le32(#cd)
    .. le32(offset)
    .. le16(0)
end

return M
