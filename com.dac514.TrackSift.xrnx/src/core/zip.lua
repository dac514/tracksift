--[[
  Read-only zip access (XRNS songs are zips). Pure Lua.

  * Entries come from the central directory, never from scanning local headers.
  * Directory entries and encrypted entries are reported but not extractable.
  * Methods: 0 (stored) and 8 (deflate). Zip64 is refused: Renoise does not
    write it, and refusing is safer than guessing.
  * Every extraction is verified against the stored CRC-32 and size.
]]

local bytes = require "src.core.bytes"
local crc32 = require "src.core.crc32"
local inflate = require "src.core.inflate"

local u16, u32 = bytes.u16, bytes.u32

local M = {}

---@class ZipEntry
---@field name string path inside the archive, forward slashes
---@field method integer
---@field crc integer
---@field csize integer compressed size
---@field size integer uncompressed size
---@field header_offset integer local header offset
---@field is_dir boolean
---@field encrypted boolean

local EOCD_SIG = "PK\5\6"
local CDIR_SIG = "PK\1\2"
local LOCAL_SIG = "PK\3\4"
local COPY_CHUNK = 1048576

---Parse the central directory.
---@param src ByteSource
---@return ZipEntry[]|nil entries, string? error
function M.entries(src)
  local size = src:size()
  if size < 22 then
    return nil, "not a zip file (too small)"
  end
  local tail_len = math.min(size, 65557)
  local tail = src:read(size - tail_len, tail_len)
  local at
  local i = #tail - 21
  while i >= 1 do
    if tail:sub(i, i + 3) == EOCD_SIG then
      at = i - 1
      break
    end
    i = i - 1
  end
  if not at then
    return nil, "not a zip file (no end of central directory)"
  end
  local count = u16(tail, at + 10)
  local cd_size = u32(tail, at + 12)
  local cd_offset = u32(tail, at + 16)
  if count == 0xFFFF or cd_size == 0xFFFFFFFF or cd_offset == 0xFFFFFFFF then
    return nil, "zip64 archives are not supported"
  end
  if cd_offset + cd_size > size then
    return nil, "corrupt zip (central directory out of range)"
  end
  local cd = src:read(cd_offset, cd_size)
  local entries = {}
  local p = 0
  for _ = 1, count do
    if cd:sub(p + 1, p + 4) ~= CDIR_SIG then
      return nil, "corrupt zip (bad central directory entry)"
    end
    local flags = u16(cd, p + 8)
    local name_len, extra_len, comment_len = u16(cd, p + 28), u16(cd, p + 30), u16(cd, p + 32)
    -- Old Renoise versions pad names with garbage after a NUL; the name ends
    -- at the first NUL (as Python's zipfile and Info-ZIP also read it).
    local name = cd:sub(p + 47, p + 46 + name_len)
    local nul = name:find("\0", 1, true)
    if nul then
      name = name:sub(1, nul - 1)
    end
    name = name:gsub("\\", "/")
    entries[#entries + 1] = {
      name = name,
      method = u16(cd, p + 10),
      crc = u32(cd, p + 16),
      csize = u32(cd, p + 20),
      size = u32(cd, p + 24),
      header_offset = u32(cd, p + 42),
      is_dir = name:sub(-1) == "/",
      encrypted = flags % 2 == 1,
    }
    p = p + 46 + name_len + extra_len + comment_len
  end
  return entries
end

---Offset of an entry's data (after its local header).
---@param src ByteSource
---@param entry ZipEntry
---@return integer
local function data_offset(src, entry)
  local h = src:read(entry.header_offset, 30)
  if h:sub(1, 4) ~= LOCAL_SIG then
    error("corrupt zip (bad local header for " .. entry.name .. ")", 0)
  end
  return entry.header_offset + 30 + u16(h, 26) + u16(h, 28)
end

---Stream an entry's uncompressed bytes to `sink`, verifying CRC and size.
---@param src ByteSource
---@param entry ZipEntry
---@param sink fun(chunk: string)
---@param yield fun()?
function M.extract(src, entry, sink, yield)
  if entry.is_dir then
    error("cannot extract a directory entry: " .. entry.name, 0)
  end
  if entry.encrypted then
    error("encrypted entry: " .. entry.name, 0)
  end
  local offset = data_offset(src, entry)
  local crc, total = 0, 0
  local function checked(chunk)
    crc = crc32.update(crc, chunk)
    total = total + #chunk
    sink(chunk)
  end
  if entry.method == 0 then
    local done = 0
    while done < entry.csize do
      local chunk = src:read(offset + done, math.min(COPY_CHUNK, entry.csize - done))
      if #chunk == 0 then
        break
      end
      checked(chunk)
      done = done + #chunk
      if yield then
        yield()
      end
    end
  elseif entry.method == 8 then
    inflate.inflate(src:read(offset, entry.csize), checked, { yield = yield })
  else
    error(("unsupported zip method %d: %s"):format(entry.method, entry.name), 0)
  end
  if total ~= entry.size then
    error(("size mismatch in %s: %d of %d bytes"):format(entry.name, total, entry.size), 0)
  end
  if crc ~= entry.crc then
    error("CRC mismatch in " .. entry.name, 0)
  end
end

---Read a whole entry into a string (small entries such as Song.xml).
---@param src ByteSource
---@param entry ZipEntry
---@return string
function M.read(src, entry)
  local out = {}
  M.extract(src, entry, function(chunk)
    out[#out + 1] = chunk
  end)
  return table.concat(out)
end

---Find an entry by exact name.
---@param entries ZipEntry[]
---@param name string
---@return ZipEntry|nil
function M.find(entries, name)
  for _, e in ipairs(entries) do
    if e.name == name then
      return e
    end
  end
  return nil
end

return M
