--[[
  Unreal music package (.umx): an Unreal Engine package whose export table
  holds one object of class "Music"; that object's data is a plain IT, S3M, XM
  or MOD. This module only finds the embedded module (`unwrap`); the registry
  then reads it with the matching reader.

  Ported from OpenMPT's soundlib/UMXTools.cpp and ContainerUMX.cpp (BSD
  licence), cross-checked with libxmp's umx_load.c. Unlike OpenMPT, every
  export entry is read in full before it is filtered, so a non-music entry
  cannot desynchronise the table walk.
]]

local bytes = require "src.core.bytes"

local u8, u16, u32 = bytes.u8, bytes.u16, bytes.u32

local M = {
  id = "umx",
  name = "Unreal (UMX)",
  extensions = { "umx" },
}

local MAGIC = "\193\131\42\158" -- C1 83 2A 9E

function M.detect(head, _)
  return head:sub(1, 4) == MAGIC
end

---Reader over a string with Unreal's compact indices.
---@param data string
---@param pos integer 0-based
local function cursor(data, pos)
  local c = {}
  function c.byte()
    if pos >= #data then
      error("UMX: unexpected end of file", 0)
    end
    local b = u8(data, pos)
    pos = pos + 1
    return b
  end
  function c.skip(n)
    pos = pos + n
  end
  function c.u32()
    if pos + 4 > #data then
      error("UMX: unexpected end of file", 0)
    end
    local v = u32(data, pos)
    pos = pos + 4
    return v
  end
  ---Compact index: sign in bit 7 of the first byte, 6 value bits, then 7 bits
  ---per continuation byte (OpenMPT's ReadIndexImpl).
  function c.index()
    local b = c.byte()
    local negative = b >= 0x80
    local result = b % 0x40
    local shift = 6
    if b % 0x80 >= 0x40 then
      repeat
        b = c.byte()
        result = result + (b % 0x80) * 2 ^ shift
        shift = shift + 7
      until b < 0x80 or shift >= 32
    end
    return negative and -result or result
  end
  function c.pos()
    return pos
  end
  return c
end

---Find the embedded module.
---@param src ByteSource
---@return ByteSource inner, string name the Music object's name and format ("Mech8.it")
function M.unwrap(src)
  local data = bytes.all(src)
  if #data < 36 or data:sub(1, 4) ~= MAGIC then
    error("not an Unreal package", 0)
  end
  local version = u16(data, 4)
  local name_count, name_offset = u32(data, 12), u32(data, 16)
  local export_count, export_offset = u32(data, 20), u32(data, 24)
  local import_count, import_offset = u32(data, 28), u32(data, 32)
  if name_count == 0 or export_count == 0 or import_count == 0 then
    error("UMX: empty package tables", 0)
  end

  local names = {}
  local c = cursor(data, name_offset)
  for i = 0, name_count - 1 do
    local ok = true
    if version >= 64 then
      ok = c.index() > 0
    end
    if ok then
      local chars = {}
      while true do
        local b = c.byte()
        if b == 0 then
          break
        end
        chars[#chars + 1] = string.char(b)
      end
      names[i] = table.concat(chars)
      c.skip(4) -- object flags
    else
      names[i] = ""
    end
  end

  -- Import table: the (lower-case) object name of each imported class,
  -- 0-based and skipping invalid entries, as OpenMPT's ReadImportTable does.
  local class_names = {}
  local n = 0
  c = cursor(data, import_offset)
  for _ = 1, import_count do
    c.index() -- class package
    c.index() -- class name
    if version >= 60 then
      c.skip(4) -- package
    else
      c.index()
    end
    local obj = c.index() -- object name
    if names[obj] then
      class_names[n] = names[obj]:lower()
      n = n + 1
    end
  end

  c = cursor(data, export_offset)
  for _ = 1, export_count do
    local class = -c.index() - 1 -- imports are referenced as -1, -2, ...
    c.index() -- parent
    if version >= 60 then
      c.skip(4) -- group
    end
    local obj_name = c.index()
    c.skip(4) -- object flags
    local size = c.index()
    local offset = size > 0 and c.index() or 0
    if class_names[class] == "music" and size > 0 and offset > 36 and offset < #data then
      local o = cursor(data, offset)
      if version < 40 then
        o.skip(8)
      end
      if version < 60 then
        o.skip(16)
      end
      o.index() -- property list terminator ("None")
      -- The format name ("it", "s3m", "xm", "mod"), as libxmp's umx_load.c reads it.
      local format_name
      if version >= 120 then
        format_name = o.index()
        o.skip(8)
      elseif version >= 100 then
        o.skip(4)
        format_name = o.index()
        o.skip(4)
      elseif version >= 62 then
        format_name = o.index()
        o.skip(4)
      else
        format_name = o.index()
      end
      local inner_size = o.index()
      local start = o.pos()
      local stop = math.min(offset + size, #data)
      if inner_size > 0 and start < stop then
        local ext = (names[format_name] or ""):lower()
        local inner_name = (names[obj_name] or "music") .. (ext ~= "" and ("." .. ext) or "")
        return bytes.slice(src, start, math.min(inner_size, stop - start)), inner_name
      end
    end
  end
  error("UMX: no music object in package", 0)
end

---Never called: the registry reads the unwrapped module instead.
function M.read(_, _)
  error("UMX is a container; read it through formats.read", 0)
end

return M
